#ifndef BUBBLE_LOD_STATE_H
#define BUBBLE_LOD_STATE_H

#include <cstdint>
#include <vector>

#include <godot_cpp/classes/global_constants.hpp>
#include <godot_cpp/core/object_id.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

// Pure data storage for the simulation LOD.
//
// Layout:
//   - pos3_ / vel3_: interleaved x,y,z float planes (3 * capacity floats each).
//   - state_codes_: one byte per slot, mirrored from the cold slab so the flat
//     passes (integration, activation, far band) and the Rust FFI can scan
//     states without touching the cold slab.
//   - cold_: per-slot cold metadata (generation, archetype, node ObjectID, ...).
//   - free_indices_: recycled slots. Generation is bumped on recycle, so stale
//     handles are rejected even though the index is reused.
//
// Handles are packed int64 values: (generation << 32) | index. Generation is
// always >= 1 and fits in 31 bits, so handles stay positive.
class SimState {
public:
	static constexpr uint8_t STATE_FROZEN = 0;
	static constexpr uint8_t STATE_ACTIVE = 1;
	static constexpr uint8_t STATE_UNSYNCED = 2;
	static constexpr uint8_t STATE_FREE = 0xFF;

	static constexpr uint64_t GENERATION_MASK = 0x7FFFFFFFull;

	// Versioned world snapshot. SAVE_MAGIC is "HYSM" in little-endian byte
	// order; SAVE_VERSION is bumped whenever the payload layout changes.
	// Version 2 adds an optional per-slot opaque payload section; version 1
	// blobs remain readable (their payload map is empty).
	static constexpr uint32_t SAVE_MAGIC = 0x4D535948;
	static constexpr uint32_t SAVE_VERSION = 2;
	static constexpr uint32_t SAVE_VERSION_MIN = 1;

	// One serialized entity payload entry. The manager converts Variant
	// payloads to/from these opaque bytes; SimState only validates that each
	// entry names a distinct live slot and fits the blob.
	struct PayloadRecord {
		uint32_t index = 0;
		PackedByteArray bytes;
	};

	struct ColdMeta {
		uint64_t generation = 1;
		uint64_t spawn_serial = 0;
		uint32_t archetype_id = 0;
		ObjectID node_oid{};
		uint32_t target = 0;
		uint16_t health = 100;
		uint8_t state = STATE_FREE;
		float rot_y = 0.0f;
	};

	SimState() = default;

	void reset();

	uint32_t capacity() const { return capacity_; }
	uint32_t alive_count() const { return alive_count_; }

	int register_archetype_id(const StringName &p_name);
	int find_archetype_id(const StringName &p_name) const;
	StringName archetype_name(uint32_t p_id) const;
	uint32_t archetype_count() const { return static_cast<uint32_t>(archetypes_.size()); }

	int64_t spawn(uint32_t p_archetype_id, const Vector3 &p_position, const Vector3 &p_velocity, float p_rot_y);
	bool despawn_by_index(uint32_t p_index);
	int validate_handle(int64_t p_handle) const;

	Vector3 get_position(uint32_t p_index) const;
	void set_position(uint32_t p_index, const Vector3 &p_position);
	Vector3 get_velocity(uint32_t p_index) const;
	void set_velocity(uint32_t p_index, const Vector3 &p_velocity);

	// Flat plane access for the Rust FFI.
	float *position_data() { return pos3_.data(); }
	const float *velocity_data() const { return vel3_.data(); }
	uint8_t *state_data() { return state_codes_.data(); }
	const uint8_t *state_data() const { return state_codes_.data(); }
	uint32_t state_count() const { return capacity_; }

	ColdMeta &meta(uint32_t p_index) { return cold_[p_index]; }
	const ColdMeta &meta(uint32_t p_index) const { return cold_[p_index]; }

	uint8_t state(uint32_t p_index) const { return cold_[p_index].state; }
	void set_state(uint32_t p_index, uint8_t p_state);

	int64_t handle_for(uint32_t p_index) const;
	uint64_t generation_for(uint32_t p_index) const { return cold_[p_index].generation & GENERATION_MASK; }
	uint64_t spawn_serial_for(uint32_t p_index) const { return cold_[p_index].spawn_serial; }

	// Serialize the whole world (archetypes, cold slab, planes, free list,
	// optional per-slot payloads) into a self-describing versioned blob:
	// magic, version, payload size, FNV-1a checksum, then the payload. ACTIVE
	// slots can be written as FROZEN so a save/load/save cycle is
	// byte-identical (nodes are not serialized).
	PackedByteArray serialize(bool p_active_as_frozen = true,
			const std::vector<PayloadRecord> &p_payloads = {}) const;

	// Validate and replace this world from a blob produced by serialize().
	// Returns OK, ERR_FILE_UNRECOGNIZED (magic/version), or ERR_FILE_CORRUPT
	// (truncated payload, checksum mismatch, inconsistent slot metadata).
	// Version 1 blobs are accepted with no payload records. On success,
	// r_payloads (when non-null) receives the validated payload entries;
	// on any error this object and r_payloads are left untouched.
	Error deserialize(const PackedByteArray &p_bytes,
			std::vector<PayloadRecord> *r_payloads = nullptr);

private:
	void grow();

	uint32_t capacity_ = 0;
	uint32_t alive_count_ = 0;
	uint64_t next_spawn_serial_ = 1;
	std::vector<float> pos3_;
	std::vector<float> vel3_;
	std::vector<uint8_t> state_codes_;
	std::vector<ColdMeta> cold_;
	std::vector<uint32_t> free_indices_;
	std::vector<StringName> archetypes_;
};

} // namespace godot

#endif // BUBBLE_LOD_STATE_H
