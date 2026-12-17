#include "sim_state.h"

#include <algorithm>
#include <cstring>
#include <utility>

#include <godot_cpp/variant/string.hpp>

namespace godot {

namespace {

constexpr uint64_t FNV_OFFSET_BASIS = 14695981039346656037ULL;
constexpr uint64_t FNV_PRIME = 1099511628211ULL;

uint64_t fnv1a(const uint8_t *p_data, size_t p_len) {
	uint64_t hash = FNV_OFFSET_BASIS;
	for (size_t i = 0; i < p_len; ++i) {
		hash ^= static_cast<uint64_t>(p_data[i]);
		hash *= FNV_PRIME;
	}
	return hash;
}

void append_u16(std::vector<uint8_t> &r_out, uint16_t p_value) {
	r_out.push_back(static_cast<uint8_t>(p_value & 0xFFu));
	r_out.push_back(static_cast<uint8_t>((p_value >> 8) & 0xFFu));
}

void append_u32(std::vector<uint8_t> &r_out, uint32_t p_value) {
	for (int i = 0; i < 4; ++i) {
		r_out.push_back(static_cast<uint8_t>((p_value >> (8 * i)) & 0xFFu));
	}
}

void append_u64(std::vector<uint8_t> &r_out, uint64_t p_value) {
	for (int i = 0; i < 8; ++i) {
		r_out.push_back(static_cast<uint8_t>((p_value >> (8 * i)) & 0xFFu));
	}
}

void append_f32(std::vector<uint8_t> &r_out, float p_value) {
	uint32_t bits = 0;
	std::memcpy(&bits, &p_value, sizeof(bits));
	append_u32(r_out, bits);
}

// Bounds-checked little-endian reader. Every accessor sets ok=false instead of
// reading past the buffer; callers check ok before using any value.
class Cursor {
public:
	Cursor(const uint8_t *p_data, size_t p_size) :
			data(p_data), size(p_size) {}

	uint8_t u8() {
		const uint8_t *p = bytes(1);
		return p ? p[0] : 0;
	}

	uint16_t u16() {
		const uint8_t *p = bytes(2);
		if (p == nullptr) {
			return 0;
		}
		return static_cast<uint16_t>(p[0]) |
				(static_cast<uint16_t>(p[1]) << 8);
	}

	uint32_t u32() {
		const uint8_t *p = bytes(4);
		if (p == nullptr) {
			return 0;
		}
		return static_cast<uint32_t>(p[0]) |
				(static_cast<uint32_t>(p[1]) << 8) |
				(static_cast<uint32_t>(p[2]) << 16) |
				(static_cast<uint32_t>(p[3]) << 24);
	}

	uint64_t u64() {
		const uint8_t *p = bytes(8);
		if (p == nullptr) {
			return 0;
		}
		uint64_t value = 0;
		for (int i = 0; i < 8; ++i) {
			value |= static_cast<uint64_t>(p[i]) << (8 * i);
		}
		return value;
	}

	float f32() {
		const uint32_t bits = u32();
		float value = 0.0f;
		std::memcpy(&value, &bits, sizeof(value));
		return value;
	}

	const uint8_t *bytes(size_t p_len) {
		if (!ok || p_len > size - pos) {
			ok = false;
			return nullptr;
		}
		const uint8_t *p = data + pos;
		pos += p_len;
		return p;
	}

	size_t remaining() const { return size - pos; }

	const uint8_t *data = nullptr;
	size_t size = 0;
	size_t pos = 0;
	bool ok = true;
};

} // namespace

void SimState::reset() {
	capacity_ = 0;
	alive_count_ = 0;
	next_spawn_serial_ = 1;
	pos3_.clear();
	vel3_.clear();
	state_codes_.clear();
	cold_.clear();
	free_indices_.clear();
	archetypes_.clear();
}

void SimState::grow() {
	const uint32_t old_capacity = capacity_;
	const uint32_t new_capacity = (old_capacity == 0) ? 256u : old_capacity * 2u;

	pos3_.resize(static_cast<size_t>(new_capacity) * 3u, 0.0f);
	vel3_.resize(static_cast<size_t>(new_capacity) * 3u, 0.0f);
	state_codes_.resize(new_capacity, STATE_FREE);
	cold_.resize(new_capacity);

	for (uint32_t i = old_capacity; i < new_capacity; ++i) {
		ColdMeta &m = cold_[i];
		m.generation = 1;
		m.spawn_serial = 0;
		m.archetype_id = 0;
		m.node_oid = ObjectID();
		m.target = 0;
		m.health = 100;
		m.state = STATE_FREE;
		m.rot_y = 0.0f;
		free_indices_.push_back(i);
	}

	capacity_ = new_capacity;
}

int SimState::register_archetype_id(const StringName &p_name) {
	for (size_t i = 0; i < archetypes_.size(); ++i) {
		if (archetypes_[i] == p_name) {
			return static_cast<int>(i);
		}
	}
	archetypes_.push_back(p_name);
	return static_cast<int>(archetypes_.size() - 1);
}

int SimState::find_archetype_id(const StringName &p_name) const {
	for (size_t i = 0; i < archetypes_.size(); ++i) {
		if (archetypes_[i] == p_name) {
			return static_cast<int>(i);
		}
	}
	return -1;
}

StringName SimState::archetype_name(uint32_t p_id) const {
	if (p_id >= archetypes_.size()) {
		return StringName();
	}
	return archetypes_[p_id];
}

int64_t SimState::spawn(uint32_t p_archetype_id, const Vector3 &p_position, const Vector3 &p_velocity, float p_rot_y) {
	if (free_indices_.empty()) {
		grow();
	}

	const uint32_t index = free_indices_.back();
	free_indices_.pop_back();

	const size_t base = static_cast<size_t>(index) * 3u;
	pos3_[base + 0] = p_position.x;
	pos3_[base + 1] = p_position.y;
	pos3_[base + 2] = p_position.z;
	vel3_[base + 0] = p_velocity.x;
	vel3_[base + 1] = p_velocity.y;
	vel3_[base + 2] = p_velocity.z;

	ColdMeta &m = cold_[index];
	m.spawn_serial = next_spawn_serial_++;
	m.archetype_id = p_archetype_id;
	m.node_oid = ObjectID();
	m.target = 0;
	m.health = 100;
	m.state = STATE_FROZEN;
	m.rot_y = p_rot_y;
	state_codes_[index] = STATE_FROZEN;

	++alive_count_;
	return handle_for(index);
}

bool SimState::despawn_by_index(uint32_t p_index) {
	if (p_index >= capacity_ || cold_[p_index].state == STATE_FREE) {
		return false;
	}

	ColdMeta &m = cold_[p_index];
	m.generation = (m.generation + 1) & GENERATION_MASK;
	if (m.generation == 0) {
		m.generation = 1;
	}
	m.state = STATE_FREE;
	m.node_oid = ObjectID();
	m.target = 0;
	m.health = 100;
	m.rot_y = 0.0f;
	state_codes_[p_index] = STATE_FREE;

	free_indices_.push_back(p_index);
	if (alive_count_ > 0) {
		--alive_count_;
	}
	return true;
}

int SimState::validate_handle(int64_t p_handle) const {
	if (p_handle <= 0) {
		return -1;
	}
	const uint64_t packed = static_cast<uint64_t>(p_handle);
	const uint32_t index = static_cast<uint32_t>(packed & 0xFFFFFFFFull);
	const uint64_t generation = (packed >> 32) & GENERATION_MASK;

	if (index >= capacity_) {
		return -1;
	}
	const ColdMeta &m = cold_[index];
	if (m.state == STATE_FREE) {
		return -1;
	}
	if ((m.generation & GENERATION_MASK) != generation) {
		return -1;
	}
	return static_cast<int>(index);
}

Vector3 SimState::get_position(uint32_t p_index) const {
	const size_t base = static_cast<size_t>(p_index) * 3u;
	return Vector3(pos3_[base + 0], pos3_[base + 1], pos3_[base + 2]);
}

void SimState::set_position(uint32_t p_index, const Vector3 &p_position) {
	const size_t base = static_cast<size_t>(p_index) * 3u;
	pos3_[base + 0] = p_position.x;
	pos3_[base + 1] = p_position.y;
	pos3_[base + 2] = p_position.z;
}

Vector3 SimState::get_velocity(uint32_t p_index) const {
	const size_t base = static_cast<size_t>(p_index) * 3u;
	return Vector3(vel3_[base + 0], vel3_[base + 1], vel3_[base + 2]);
}

void SimState::set_velocity(uint32_t p_index, const Vector3 &p_velocity) {
	const size_t base = static_cast<size_t>(p_index) * 3u;
	vel3_[base + 0] = p_velocity.x;
	vel3_[base + 1] = p_velocity.y;
	vel3_[base + 2] = p_velocity.z;
}

void SimState::set_state(uint32_t p_index, uint8_t p_state) {
	cold_[p_index].state = p_state;
	state_codes_[p_index] = p_state;
}

int64_t SimState::handle_for(uint32_t p_index) const {
	const uint64_t generation = cold_[p_index].generation & GENERATION_MASK;
	return static_cast<int64_t>((generation << 32) | static_cast<uint64_t>(p_index));
}

PackedByteArray SimState::serialize(bool p_active_as_frozen,
		const std::vector<PayloadRecord> &p_payloads) const {
	std::vector<const PayloadRecord *> payloads;
	payloads.reserve(p_payloads.size());
	for (const PayloadRecord &record : p_payloads) {
		if (record.index >= capacity_ || cold_[record.index].state == STATE_FREE) {
			continue;
		}
		payloads.push_back(&record);
	}
	std::sort(payloads.begin(), payloads.end(),
			[](const PayloadRecord *p_a, const PayloadRecord *p_b) {
				return p_a->index < p_b->index;
			});
	// deserialize() rejects duplicate slot records, so keep only the first
	// record per slot and stay self-consistent for any caller.
	if (payloads.size() > 1) {
		size_t unique_count = 1;
		for (size_t i = 1; i < payloads.size(); ++i) {
			if (payloads[i]->index != payloads[unique_count - 1]->index) {
				payloads[unique_count++] = payloads[i];
			}
		}
		payloads.resize(unique_count);
	}

	size_t payload_bytes = 4;
	for (const PayloadRecord *record : payloads) {
		payload_bytes += 8u + static_cast<size_t>(record->bytes.size());
	}

	std::vector<uint8_t> payload;
	payload.reserve(64 + archetypes_.size() * 16 + static_cast<size_t>(capacity_) * 55 +
			free_indices_.size() * 4 + payload_bytes);

	append_u32(payload, capacity_);
	append_u32(payload, alive_count_);
	append_u64(payload, next_spawn_serial_);

	append_u32(payload, static_cast<uint32_t>(archetypes_.size()));
	for (const StringName &name : archetypes_) {
		const CharString utf8 = String(name).utf8();
		const uint32_t length = static_cast<uint32_t>(utf8.length());
		append_u32(payload, length);
		if (length > 0) {
			const uint8_t *bytes = reinterpret_cast<const uint8_t *>(utf8.get_data());
			payload.insert(payload.end(), bytes, bytes + length);
		}
	}

	append_u32(payload, capacity_);
	for (uint32_t i = 0; i < capacity_; ++i) {
		const ColdMeta &m = cold_[i];
		const uint8_t state = (p_active_as_frozen && m.state == STATE_ACTIVE) ? STATE_FROZEN : m.state;

		append_u64(payload, m.generation & GENERATION_MASK);
		append_u64(payload, m.spawn_serial);
		append_u32(payload, m.archetype_id);
		append_u32(payload, m.target);
		append_u16(payload, m.health);
		payload.push_back(state);
		append_f32(payload, m.rot_y);

		const size_t base = static_cast<size_t>(i) * 3u;
		append_f32(payload, pos3_[base + 0]);
		append_f32(payload, pos3_[base + 1]);
		append_f32(payload, pos3_[base + 2]);
		append_f32(payload, vel3_[base + 0]);
		append_f32(payload, vel3_[base + 1]);
		append_f32(payload, vel3_[base + 2]);
	}

	append_u32(payload, static_cast<uint32_t>(free_indices_.size()));
	for (uint32_t index : free_indices_) {
		append_u32(payload, index);
	}

	// Version 2 payload tail. Entries are sorted by slot index so the blob is
	// deterministic regardless of the caller's container order.
	append_u32(payload, static_cast<uint32_t>(payloads.size()));
	for (const PayloadRecord *record : payloads) {
		const PackedByteArray &bytes = record->bytes;
		append_u32(payload, record->index);
		append_u32(payload, static_cast<uint32_t>(bytes.size()));
		if (bytes.size() > 0) {
			const uint8_t *data = reinterpret_cast<const uint8_t *>(bytes.ptr());
			payload.insert(payload.end(), data, data + bytes.size());
		}
	}

	std::vector<uint8_t> blob;
	blob.reserve(24 + payload.size());
	append_u32(blob, SAVE_MAGIC);
	append_u32(blob, SAVE_VERSION);
	append_u64(blob, static_cast<uint64_t>(payload.size()));
	append_u64(blob, fnv1a(payload.data(), payload.size()));
	blob.insert(blob.end(), payload.begin(), payload.end());

	PackedByteArray result;
	const int64_t size = static_cast<int64_t>(blob.size());
	if (size <= 0 || result.resize(size) != OK) {
		return PackedByteArray();
	}
	std::memcpy(result.ptrw(), blob.data(), blob.size());
	return result;
}

Error SimState::deserialize(const PackedByteArray &p_bytes,
		std::vector<PayloadRecord> *r_payloads) {
	constexpr size_t HEADER_SIZE = 24;
	constexpr uint32_t MAX_CAPACITY = 4000000;
	constexpr uint32_t MAX_ARCHETYPES = 4096;
	constexpr uint32_t MAX_NAME_BYTES = 1 << 20;

	if (p_bytes.size() < static_cast<int64_t>(HEADER_SIZE)) {
		return ERR_FILE_CORRUPT;
	}

	Cursor cursor(reinterpret_cast<const uint8_t *>(p_bytes.ptr()), static_cast<size_t>(p_bytes.size()));
	const uint32_t magic = cursor.u32();
	const uint32_t version = cursor.u32();
	const uint64_t payload_size = cursor.u64();
	const uint64_t checksum = cursor.u64();
	if (!cursor.ok) {
		return ERR_FILE_CORRUPT;
	}
	if (magic != SAVE_MAGIC || version < SAVE_VERSION_MIN || version > SAVE_VERSION) {
		return ERR_FILE_UNRECOGNIZED;
	}
	if (payload_size != static_cast<uint64_t>(cursor.remaining())) {
		return ERR_FILE_CORRUPT;
	}
	if (fnv1a(cursor.data + cursor.pos, static_cast<size_t>(payload_size)) != checksum) {
		return ERR_FILE_CORRUPT;
	}

	const uint32_t capacity = cursor.u32();
	const uint32_t alive_count = cursor.u32();
	const uint64_t next_spawn_serial = cursor.u64();
	if (!cursor.ok || capacity > MAX_CAPACITY || next_spawn_serial == 0) {
		return ERR_FILE_CORRUPT;
	}

	const uint32_t archetype_count = cursor.u32();
	if (!cursor.ok || archetype_count > MAX_ARCHETYPES) {
		return ERR_FILE_CORRUPT;
	}

	std::vector<StringName> archetypes;
	archetypes.reserve(archetype_count);
	for (uint32_t i = 0; i < archetype_count; ++i) {
		const uint32_t length = cursor.u32();
		if (!cursor.ok || length > MAX_NAME_BYTES) {
			return ERR_FILE_CORRUPT;
		}
		const uint8_t *bytes = cursor.bytes(length);
		if (!cursor.ok) {
			return ERR_FILE_CORRUPT;
		}
		const StringName name = (length == 0) ? StringName() : StringName(String::utf8(reinterpret_cast<const char *>(bytes), length));
		for (const StringName &existing : archetypes) {
			if (existing == name) {
				return ERR_FILE_CORRUPT;
			}
		}
		archetypes.push_back(name);
	}

	const uint32_t slot_count = cursor.u32();
	if (!cursor.ok || slot_count != capacity) {
		return ERR_FILE_CORRUPT;
	}
	// Each serialized slot occupies at least 55 bytes (see serialize()). Reject
	// a capacity that the remaining payload cannot possibly hold before
	// allocating planes for it; otherwise a tiny crafted file could make the
	// loader reserve hundreds of megabytes.
	constexpr uint64_t MIN_SLOT_BYTES = 55;
	if (static_cast<uint64_t>(capacity) * MIN_SLOT_BYTES > static_cast<uint64_t>(cursor.remaining())) {
		return ERR_FILE_CORRUPT;
	}

	std::vector<ColdMeta> cold;
	cold.resize(capacity);
	std::vector<float> positions(static_cast<size_t>(capacity) * 3u, 0.0f);
	std::vector<float> velocities(static_cast<size_t>(capacity) * 3u, 0.0f);
	std::vector<uint8_t> states(capacity, STATE_FREE);
	std::vector<uint8_t> is_free(capacity, 0);
	uint32_t live_count = 0;

	for (uint32_t i = 0; i < capacity; ++i) {
		ColdMeta meta;
		meta.generation = cursor.u64();
		meta.spawn_serial = cursor.u64();
		meta.archetype_id = cursor.u32();
		meta.target = cursor.u32();
		meta.health = cursor.u16();
		meta.state = cursor.u8();
		meta.rot_y = cursor.f32();
		const size_t base = static_cast<size_t>(i) * 3u;
		positions[base + 0] = cursor.f32();
		positions[base + 1] = cursor.f32();
		positions[base + 2] = cursor.f32();
		velocities[base + 0] = cursor.f32();
		velocities[base + 1] = cursor.f32();
		velocities[base + 2] = cursor.f32();
		if (!cursor.ok) {
			return ERR_FILE_CORRUPT;
		}

		if (meta.generation == 0 || meta.generation > GENERATION_MASK) {
			return ERR_FILE_CORRUPT;
		}
		// ACTIVE is never written by a compliant save, but converting it to
		// FROZEN makes a legacy/hand-edited blob loadable without nodes.
		if (meta.state == STATE_ACTIVE) {
			meta.state = STATE_FROZEN;
		}
		if (meta.state != STATE_FROZEN && meta.state != STATE_UNSYNCED && meta.state != STATE_FREE) {
			return ERR_FILE_CORRUPT;
		}
		if (meta.state == STATE_FREE) {
			is_free[i] = 1;
		} else {
			++live_count;
			if (meta.archetype_id >= archetype_count) {
				return ERR_FILE_CORRUPT;
			}
		}
		meta.node_oid = ObjectID();
		cold[i] = meta;
		states[i] = meta.state;
	}

	if (live_count != alive_count) {
		return ERR_FILE_CORRUPT;
	}

	const uint32_t free_count = cursor.u32();
	if (!cursor.ok || free_count > capacity) {
		return ERR_FILE_CORRUPT;
	}
	std::vector<uint32_t> free_indices;
	free_indices.reserve(free_count);
	std::vector<uint8_t> seen(capacity, 0);
	for (uint32_t i = 0; i < free_count; ++i) {
		const uint32_t index = cursor.u32();
		if (!cursor.ok || index >= capacity || !is_free[index] || seen[index]) {
			return ERR_FILE_CORRUPT;
		}
		seen[index] = 1;
		free_indices.push_back(index);
	}

	std::vector<PayloadRecord> payloads;
	if (version >= 2) {
		const uint32_t payload_count = cursor.u32();
		if (!cursor.ok || payload_count > capacity) {
			return ERR_FILE_CORRUPT;
		}
		payloads.reserve(payload_count);
		std::vector<uint8_t> payload_seen(capacity, 0);
		for (uint32_t i = 0; i < payload_count; ++i) {
			PayloadRecord record;
			record.index = cursor.u32();
			const uint32_t length = cursor.u32();
			if (!cursor.ok || record.index >= capacity || is_free[record.index] ||
					payload_seen[record.index]) {
				return ERR_FILE_CORRUPT;
			}
			if (static_cast<uint64_t>(length) > cursor.remaining()) {
				return ERR_FILE_CORRUPT;
			}
			const uint8_t *bytes = cursor.bytes(length);
			if (!cursor.ok) {
				return ERR_FILE_CORRUPT;
			}
			if (record.bytes.resize(static_cast<int64_t>(length)) != OK) {
				return ERR_FILE_CORRUPT;
			}
			if (length > 0) {
				std::memcpy(record.bytes.ptrw(), bytes, length);
			}
			payload_seen[record.index] = 1;
			payloads.push_back(std::move(record));
		}
	}

	if (!cursor.ok || cursor.remaining() != 0 || free_count != capacity - live_count) {
		return ERR_FILE_CORRUPT;
	}

	capacity_ = capacity;
	alive_count_ = alive_count;
	next_spawn_serial_ = next_spawn_serial;
	pos3_ = std::move(positions);
	vel3_ = std::move(velocities);
	state_codes_ = std::move(states);
	cold_ = std::move(cold);
	free_indices_ = std::move(free_indices);
	archetypes_ = std::move(archetypes);
	if (r_payloads != nullptr) {
		*r_payloads = std::move(payloads);
	}
	return OK;
}

} // namespace godot
