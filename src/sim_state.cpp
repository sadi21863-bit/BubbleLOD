#include "sim_state.h"

namespace godot {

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

} // namespace godot
