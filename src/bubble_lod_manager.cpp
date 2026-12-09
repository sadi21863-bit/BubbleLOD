#include "bubble_lod_manager.h"

#include "bubble_lod_config.h"

#include <algorithm>
#include <chrono>
#include <utility>

#include <godot_cpp/classes/global_constants.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/geometry_instance3d.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/scene_tree.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/error_macros.hpp>
#include <godot_cpp/core/memory.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/core/print_string.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/basis.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace godot {

namespace {

String state_to_string(uint8_t p_state) {
	switch (p_state) {
		case SimState::STATE_FROZEN:
			return String("frozen");
		case SimState::STATE_ACTIVE:
			return String("active");
		case SimState::STATE_UNSYNCED:
			return String("unsynced");
		default:
			return String("unknown");
	}
}

double distance_squared(const Vector3 &p_a, const Vector3 &p_b) {
	const double dx = static_cast<double>(p_a.x) - static_cast<double>(p_b.x);
	const double dy = static_cast<double>(p_a.y) - static_cast<double>(p_b.y);
	const double dz = static_cast<double>(p_a.z) - static_cast<double>(p_b.z);
	return dx * dx + dy * dy + dz * dz;
}

// Sanity limit for load_world(); a 4M-slot world is ~250 MB of planes and
// slabs, so anything larger is almost certainly a corrupt length field.
constexpr uint64_t MAX_SAVE_BYTES = 512ull * 1024ull * 1024ull;

} // namespace

BubbleLODManager::BubbleLODManager() = default;

BubbleLODManager::~BubbleLODManager() {
	// Node's NOTIFICATION_PREDELETE deletes children (active nodes and PoolRoot)
	// before this destructor runs, so there is nothing left to free here. Just
	// make sure no Callable can call back into a partially destroyed manager.
	shutting_down_ = true;
	active_by_index_.clear();
	watchdog_by_index_.clear();
	archetypes_.clear();
}

void BubbleLODManager::set_activate_radius(double p_radius) {
	activate_radius_ = (p_radius < 0.0) ? 0.0 : p_radius;
	if (deactivate_radius_ < activate_radius_) {
		deactivate_radius_ = activate_radius_;
	}
}

void BubbleLODManager::set_deactivate_radius(double p_radius) {
	deactivate_radius_ = (p_radius < activate_radius_) ? activate_radius_ : p_radius;
}

void BubbleLODManager::set_sim_tick_hz(double p_hz) {
	sim_tick_hz_ = (p_hz < 1.0) ? 1.0 : p_hz;
}

void BubbleLODManager::set_spawn_budget_per_frame(int p_budget) {
	spawn_budget_per_frame_ = (p_budget < 0) ? 0 : p_budget;
}

void BubbleLODManager::set_pool_max_size(int p_max) {
	pool_max_size_ = (p_max < 0) ? 0 : p_max;
}

void BubbleLODManager::set_far_visual_radius(double p_radius) {
	far_visual_radius_ = (p_radius < 0.0) ? 0.0 : p_radius;
	if (far_visual_radius_ <= activate_radius_) {
		hide_far_visuals();
	}
}

void BubbleLODManager::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_activate_radius", "radius"), &BubbleLODManager::set_activate_radius);
	ClassDB::bind_method(D_METHOD("get_activate_radius"), &BubbleLODManager::get_activate_radius);
	ClassDB::bind_method(D_METHOD("set_deactivate_radius", "radius"), &BubbleLODManager::set_deactivate_radius);
	ClassDB::bind_method(D_METHOD("get_deactivate_radius"), &BubbleLODManager::get_deactivate_radius);
	ClassDB::bind_method(D_METHOD("set_sim_tick_hz", "hz"), &BubbleLODManager::set_sim_tick_hz);
	ClassDB::bind_method(D_METHOD("get_sim_tick_hz"), &BubbleLODManager::get_sim_tick_hz);
	ClassDB::bind_method(D_METHOD("set_spawn_budget_per_frame", "budget"), &BubbleLODManager::set_spawn_budget_per_frame);
	ClassDB::bind_method(D_METHOD("get_spawn_budget_per_frame"), &BubbleLODManager::get_spawn_budget_per_frame);
	ClassDB::bind_method(D_METHOD("set_player_path", "path"), &BubbleLODManager::set_player_path);
	ClassDB::bind_method(D_METHOD("get_player_path"), &BubbleLODManager::get_player_path);
	ClassDB::bind_method(D_METHOD("set_pool_allow_grow", "allow"), &BubbleLODManager::set_pool_allow_grow);
	ClassDB::bind_method(D_METHOD("get_pool_allow_grow"), &BubbleLODManager::get_pool_allow_grow);
	ClassDB::bind_method(D_METHOD("set_pool_max_size", "max_size"), &BubbleLODManager::set_pool_max_size);
	ClassDB::bind_method(D_METHOD("get_pool_max_size"), &BubbleLODManager::get_pool_max_size);
	ClassDB::bind_method(D_METHOD("set_simulate_when_paused", "enabled"), &BubbleLODManager::set_simulate_when_paused);
	ClassDB::bind_method(D_METHOD("get_simulate_when_paused"), &BubbleLODManager::get_simulate_when_paused);
	ClassDB::bind_method(D_METHOD("set_far_visual_radius", "radius"), &BubbleLODManager::set_far_visual_radius);
	ClassDB::bind_method(D_METHOD("get_far_visual_radius"), &BubbleLODManager::get_far_visual_radius);

	ClassDB::bind_method(D_METHOD("register_archetype", "name", "scene", "pool_size"), &BubbleLODManager::register_archetype);
	ClassDB::bind_method(D_METHOD("spawn", "archetype", "position", "rotation_y"), &BubbleLODManager::spawn);
	ClassDB::bind_method(D_METHOD("despawn", "handle"), &BubbleLODManager::despawn);
	ClassDB::bind_method(D_METHOD("get_state", "handle"), &BubbleLODManager::get_state);
	ClassDB::bind_method(D_METHOD("set_entity_velocity", "handle", "velocity"), &BubbleLODManager::set_entity_velocity);
	ClassDB::bind_method(D_METHOD("query_radius", "center", "radius"), &BubbleLODManager::query_radius);
	ClassDB::bind_method(D_METHOD("debug_stats"), &BubbleLODManager::debug_stats);
	ClassDB::bind_method(D_METHOD("debug_set_focus", "position"), &BubbleLODManager::debug_set_focus);
	ClassDB::bind_method(D_METHOD("debug_force_tick", "delta"), &BubbleLODManager::debug_force_tick);
	ClassDB::bind_method(D_METHOD("save_world", "path"), &BubbleLODManager::save_world);
	ClassDB::bind_method(D_METHOD("load_world", "path"), &BubbleLODManager::load_world);

	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "activate_radius", PROPERTY_HINT_RANGE, "0,2000,1,or_greater"), "set_activate_radius", "get_activate_radius");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "deactivate_radius", PROPERTY_HINT_RANGE, "0,2000,1,or_greater"), "set_deactivate_radius", "get_deactivate_radius");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sim_tick_hz", PROPERTY_HINT_RANGE, "1,240,0.1,or_greater"), "set_sim_tick_hz", "get_sim_tick_hz");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "spawn_budget_per_frame", PROPERTY_HINT_RANGE, "0,4096,1,or_greater"), "set_spawn_budget_per_frame", "get_spawn_budget_per_frame");
	ADD_PROPERTY(PropertyInfo(Variant::NODE_PATH, "player_path"), "set_player_path", "get_player_path");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "pool_allow_grow"), "set_pool_allow_grow", "get_pool_allow_grow");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "pool_max_size", PROPERTY_HINT_RANGE, "0,1000000,1,or_greater"), "set_pool_max_size", "get_pool_max_size");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "simulate_when_paused"), "set_simulate_when_paused", "get_simulate_when_paused");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "far_visual_radius", PROPERTY_HINT_RANGE, "0,5000,1,or_greater"), "set_far_visual_radius", "get_far_visual_radius");

	ADD_SIGNAL(MethodInfo("entity_activated",
			PropertyInfo(Variant::INT, "index"),
			PropertyInfo(Variant::INT, "generation"),
			PropertyInfo(Variant::OBJECT, "node", PROPERTY_HINT_NODE_TYPE, "Node3D")));
	ADD_SIGNAL(MethodInfo("entity_deactivated",
			PropertyInfo(Variant::INT, "index"),
			PropertyInfo(Variant::INT, "generation")));
	ADD_SIGNAL(MethodInfo("pool_exhausted",
			PropertyInfo(Variant::STRING_NAME, "archetype")));
	ADD_SIGNAL(MethodInfo("focus_lost"));
}

void BubbleLODManager::_notification(int p_what) {
	if (p_what == NOTIFICATION_PREDELETE) {
		// Children are removed/deleted right after this notification. Ignore
		// watchdog callbacks during that teardown.
		shutting_down_ = true;
	}
}

void BubbleLODManager::_ready() {
	set_physics_process(true);
	ensure_pool_root();

#if BUBBLE_LOD_ACTIVE_PROFILE == BUBBLE_LOD_PROFILE_RUSTCORE
	// The static library is linked at build time; this also proves the expected
	// ABI generation is the one actually present at runtime.
	if (sim_core_version() != 1) {
		ERR_PRINT("bubble_lod: unexpected Rust core version (expected 1).");
	}
#endif
}

Node *BubbleLODManager::ensure_pool_root() {
	if (pool_root_ == nullptr) {
		pool_root_ = memnew(Node);
		pool_root_->set_name("PoolRoot");
		add_child(pool_root_);
	}
	return pool_root_;
}

Node3D *BubbleLODManager::instantiate_archetype(const ArchetypeRuntime &p_archetype) {
	if (p_archetype.scene.is_null()) {
		return nullptr;
	}

	Node *instance = p_archetype.scene->instantiate();
	if (instance == nullptr) {
		ERR_PRINT("bubble_lod: PackedScene::instantiate() returned null for an archetype.");
		return nullptr;
	}

	Node3D *node = Object::cast_to<Node3D>(instance);
	if (node == nullptr) {
		ERR_PRINT("bubble_lod: archetype scene root must be a Node3D; instance discarded.");
		memdelete(instance);
		return nullptr;
	}
	return node;
}

void BubbleLODManager::register_archetype(const StringName &p_name, const Ref<PackedScene> &p_scene, int p_pool_size) {
	if (p_name.is_empty()) {
		ERR_PRINT("bubble_lod: register_archetype() called with an empty name.");
		return;
	}
	if (p_scene.is_null()) {
		ERR_PRINT("bubble_lod: register_archetype() called with a null PackedScene.");
		return;
	}

	const int id = sim_.register_archetype_id(p_name);
	ArchetypeRuntime &archetype = archetypes_[static_cast<uint32_t>(id)];
	archetype.id = static_cast<uint32_t>(id);
	archetype.name = p_name;
	archetype.scene = p_scene;

	// Re-registering an archetype may swap its scene; rebuild the far visual
	// from the new scene on the next tick.
	if (archetype.far_instance != nullptr) {
		archetype.far_instance->queue_free();
		archetype.far_instance = nullptr;
	}
	archetype.far_multimesh = Ref<MultiMesh>();
	archetype.far_mesh = Ref<Mesh>();
	archetype.far_material = Ref<Material>();
	archetype.far_indices.clear();

	ensure_pool_root();

	const int count = (p_pool_size < 0) ? 0 : p_pool_size;
	for (int i = 0; i < count; ++i) {
		Node3D *node = instantiate_archetype(archetype);
		if (node == nullptr) {
			break;
		}
		if (i == 0) {
			extract_far_visual(archetype, node);
		}
		park_node(node);
		archetype.pool.push_back(ObjectID(node->get_instance_id()));
	}

	// With pool_size 0 there is no pooled node to inspect; instantiate one
	// probe so far visuals still work for lazily grown pools.
	if (archetype.far_mesh.is_null()) {
		Node3D *probe = instantiate_archetype(archetype);
		if (probe != nullptr) {
			extract_far_visual(archetype, probe);
			memdelete(probe);
		}
	}
}

Node3D *BubbleLODManager::acquire_node(uint32_t p_archetype_id, bool &r_exhausted) {
	r_exhausted = false;

	auto it = archetypes_.find(p_archetype_id);
	if (it == archetypes_.end()) {
		return nullptr;
	}

	ArchetypeRuntime &archetype = it->second;
	while (!archetype.pool.empty()) {
		const ObjectID object_id = archetype.pool.back();
		archetype.pool.pop_back();

		// The pool stores ObjectIDs, not raw pointers: a parked node can be
		// freed externally (e.g. a script deleting children of PoolRoot). In
		// that case the entry is stale and must be discarded, not dereferenced.
		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(object_id));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node != nullptr && !node->is_queued_for_deletion()) {
			return node;
		}
	}

	if (!pool_allow_grow_) {
		r_exhausted = true;
		return nullptr;
	}

	if (pool_max_size_ > 0 && live_node_count() >= pool_max_size_) {
		r_exhausted = true;
		return nullptr;
	}

	Node3D *node = instantiate_archetype(archetype);
	if (node == nullptr) {
		r_exhausted = true;
		return nullptr;
	}
	return node;
}

int BubbleLODManager::live_node_count() const {
	int total = static_cast<int>(active_by_index_.size());
	for (const auto &entry : archetypes_) {
		total += static_cast<int>(entry.second.pool.size());
	}
	return total;
}

MeshInstance3D *BubbleLODManager::find_mesh_instance(Node *p_node) const {
	if (p_node == nullptr) {
		return nullptr;
	}
	if (MeshInstance3D *mesh_instance = Object::cast_to<MeshInstance3D>(p_node)) {
		return mesh_instance;
	}
	for (int32_t i = 0; i < p_node->get_child_count(); ++i) {
		MeshInstance3D *found = find_mesh_instance(p_node->get_child(i));
		if (found != nullptr) {
			return found;
		}
	}
	return nullptr;
}

void BubbleLODManager::extract_far_visual(ArchetypeRuntime &r_archetype, Node *p_node) {
	MeshInstance3D *mesh_instance = find_mesh_instance(p_node);
	if (mesh_instance == nullptr) {
		return;
	}
	const Ref<Mesh> mesh = mesh_instance->get_mesh();
	if (mesh.is_null()) {
		return;
	}
	r_archetype.far_mesh = mesh;
	r_archetype.far_material = mesh_instance->get_active_material(0);
	r_archetype.far_scale = mesh_instance->get_scale();
}

void BubbleLODManager::ensure_far_instance(ArchetypeRuntime &r_archetype) {
	if (r_archetype.far_instance != nullptr || r_archetype.far_mesh.is_null()) {
		return;
	}

	r_archetype.far_multimesh.instantiate();
	r_archetype.far_multimesh->set_transform_format(MultiMesh::TRANSFORM_3D);
	r_archetype.far_multimesh->set_mesh(r_archetype.far_mesh);
	r_archetype.far_multimesh->set_instance_count(0);

	r_archetype.far_instance = memnew(MultiMeshInstance3D);
	r_archetype.far_instance->set_name(String("FarVisual_") + String(r_archetype.name));
	r_archetype.far_instance->set_as_top_level(true);
	r_archetype.far_instance->set_multimesh(r_archetype.far_multimesh);
	// The band is a moving background population: shadows and GI would double
	// the draw cost for no visual benefit at 150-450 m.
	r_archetype.far_instance->set_cast_shadows_setting(GeometryInstance3D::SHADOW_CASTING_SETTING_OFF);
	r_archetype.far_instance->set_gi_mode(GeometryInstance3D::GI_MODE_DISABLED);
	if (r_archetype.far_material.is_valid()) {
		r_archetype.far_instance->set_material_override(r_archetype.far_material);
	}
	r_archetype.far_instance->set_visible(false);
	add_child(r_archetype.far_instance);
}

void BubbleLODManager::hide_far_visuals() {
	for (auto &entry : archetypes_) {
		ArchetypeRuntime &archetype = entry.second;
		archetype.far_indices.clear();
		if (archetype.far_instance != nullptr) {
			archetype.far_instance->set_visible(false);
		}
	}
}

void BubbleLODManager::update_far_visuals(const Vector3 &p_focus) {
	if (far_visual_radius_ <= 0.0 || far_visual_radius_ <= activate_radius_) {
		hide_far_visuals();
		return;
	}

	for (auto &entry : archetypes_) {
		entry.second.far_indices.clear();
	}

	const double activate_sq = activate_radius_ * activate_radius_;
	const double far_sq = far_visual_radius_ * far_visual_radius_;
	const uint32_t capacity = sim_.capacity();
	const uint8_t *states = sim_.state_data();
	for (uint32_t i = 0; i < capacity; ++i) {
		if (states[i] != SimState::STATE_FROZEN) {
			continue;
		}
		auto it = archetypes_.find(sim_.meta(i).archetype_id);
		if (it == archetypes_.end() || it->second.far_mesh.is_null()) {
			continue;
		}
		const double dist_sq = distance_squared(sim_.get_position(i), p_focus);
		if (dist_sq <= activate_sq || dist_sq > far_sq) {
			continue;
		}
		it->second.far_indices.push_back(i);
	}

	for (auto &entry : archetypes_) {
		ArchetypeRuntime &archetype = entry.second;
		if (archetype.far_indices.empty()) {
			if (archetype.far_instance != nullptr) {
				archetype.far_instance->set_visible(false);
			}
			continue;
		}

		ensure_far_instance(archetype);
		if (archetype.far_instance == nullptr || archetype.far_multimesh.is_null()) {
			continue;
		}

		const int32_t count = static_cast<int32_t>(archetype.far_indices.size());
		uint32_t far_capacity = archetype.far_capacity;
		if (far_capacity < static_cast<uint32_t>(count)) {
			uint32_t new_capacity = (far_capacity == 0) ? 1u : far_capacity;
			while (new_capacity < static_cast<uint32_t>(count)) {
				new_capacity *= 2u;
			}
			if (archetype.far_buffer.resize(static_cast<int64_t>(new_capacity) * 12) != OK) {
				ERR_PRINT("bubble_lod: failed to resize the far-visual buffer.");
				continue;
			}
			archetype.far_multimesh->set_instance_count(static_cast<int32_t>(new_capacity));
			archetype.far_capacity = new_capacity;
		}
		archetype.far_multimesh->set_visible_instance_count(count);

		float *data = archetype.far_buffer.ptrw();
		AABB bounds(sim_.get_position(archetype.far_indices[0]), Vector3());
		for (int32_t j = 0; j < count; ++j) {
			const uint32_t index = archetype.far_indices[static_cast<size_t>(j)];
			const SimState::ColdMeta &meta = sim_.meta(index);
			const Vector3 position = sim_.get_position(index);
			const Basis basis(Vector3::UP, meta.rot_y, archetype.far_scale);
			const size_t base = static_cast<size_t>(j) * 12u;
			// MultiMesh 3D buffer layout: three basis rows, each followed by
			// the matching origin component.
			data[base + 0] = basis.rows[0][0];
			data[base + 1] = basis.rows[0][1];
			data[base + 2] = basis.rows[0][2];
			data[base + 3] = position.x;
			data[base + 4] = basis.rows[1][0];
			data[base + 5] = basis.rows[1][1];
			data[base + 6] = basis.rows[1][2];
			data[base + 7] = position.y;
			data[base + 8] = basis.rows[2][0];
			data[base + 9] = basis.rows[2][1];
			data[base + 10] = basis.rows[2][2];
			data[base + 11] = position.z;
			bounds.expand_to(position);
		}
		archetype.far_multimesh->set_buffer(archetype.far_buffer);
		bounds.grow_by(2.0f);
		archetype.far_multimesh->set_custom_aabb(bounds);
		archetype.far_instance->set_visible(true);
	}
}

void BubbleLODManager::park_node(Node3D *p_node) {
	if (p_node == nullptr) {
		return;
	}

	Node *root = ensure_pool_root();
	despawn_in_progress_ = true;
	if (p_node->get_parent() != root) {
		if (p_node->get_parent() != nullptr) {
			p_node->reparent(root, false);
		} else {
			root->add_child(p_node);
		}
	}
	despawn_in_progress_ = false;

	p_node->set_visible(false);
	p_node->set_process_mode(PROCESS_MODE_DISABLED);
}

void BubbleLODManager::release_node(uint32_t p_index, Node3D *p_node) {
	if (p_node == nullptr) {
		return;
	}

	// Read the archetype before the slot is reused; this is what makes the
	// node available for the next activation of the same archetype.
	const uint32_t archetype_id = sim_.meta(p_index).archetype_id;
	park_node(p_node);

	auto it = archetypes_.find(archetype_id);
	if (it != archetypes_.end()) {
		it->second.pool.push_back(ObjectID(p_node->get_instance_id()));
	}
}

void BubbleLODManager::connect_watchdog(uint32_t p_index, Node3D *p_node) {
	if (p_node == nullptr) {
		return;
	}
	Callable callable = callable_mp(this, &BubbleLODManager::_on_node_tree_exiting)
			.bind(static_cast<int64_t>(p_index), static_cast<int64_t>(sim_.generation_for(p_index)));
	p_node->connect("tree_exiting", callable, Object::CONNECT_ONE_SHOT);
	watchdog_by_index_[p_index] = callable;
}

void BubbleLODManager::disconnect_watchdog(uint32_t p_index, Node3D *p_node) {
	auto it = watchdog_by_index_.find(p_index);
	if (it == watchdog_by_index_.end()) {
		return;
	}
	if (p_node != nullptr) {
		p_node->disconnect("tree_exiting", it->second);
	}
	watchdog_by_index_.erase(it);
}

void BubbleLODManager::mark_unsynced(uint32_t p_index) {
	sim_.meta(p_index).node_oid = ObjectID();
	sim_.set_state(p_index, SimState::STATE_UNSYNCED);
}

void BubbleLODManager::activate_index(uint32_t p_index, Node3D *p_node) {
	if (p_node == nullptr) {
		return;
	}

	if (p_node->get_parent() != this) {
		if (p_node->get_parent() != nullptr) {
			p_node->reparent(this, false);
		} else {
			add_child(p_node);
		}
	}

	p_node->set_process_mode(PROCESS_MODE_INHERIT);
	p_node->set_visible(true);
	// The manager is a plain Node, so a Node3D parented under it would inherit
	// an identity transform and could also be nested under a transformed
	// Node3D (e.g. a scene root). Top-level makes the node's transform truly
	// world-space, so set_global_position() is exact regardless of where the
	// manager lives in the scene tree.
	p_node->set_as_top_level(true);
	p_node->set_global_position(sim_.get_position(p_index));

	// Apply the slot's yaw as a delta so the node's current pitch/roll and
	// scale survive activation. Only yaw is authoritative in SimState.
	const Basis current_basis = p_node->get_basis();
	const real_t current_yaw = p_node->get_rotation().y;
	const real_t yaw_delta = static_cast<real_t>(sim_.meta(p_index).rot_y) - current_yaw;
	p_node->set_basis(current_basis.rotated(Vector3::UP, yaw_delta));

	sim_.meta(p_index).node_oid = ObjectID(p_node->get_instance_id());
	active_by_index_[p_index] = p_node;
	sim_.set_state(p_index, SimState::STATE_ACTIVE);
	connect_watchdog(p_index, p_node);

	emit_signal("entity_activated",
			static_cast<int64_t>(p_index),
			static_cast<int64_t>(sim_.generation_for(p_index)),
			p_node);
	++activations_last_tick_;
}

void BubbleLODManager::pull_active_positions() {
	for (auto it = active_by_index_.begin(); it != active_by_index_.end();) {
		const uint32_t index = it->first;
		if (index >= sim_.capacity() || sim_.state(index) != SimState::STATE_ACTIVE) {
			watchdog_by_index_.erase(index);
			it = active_by_index_.erase(it);
			continue;
		}

		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(sim_.meta(index).node_oid));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node == nullptr) {
			// The watchdog normally handles this synchronously; this is the
			// defensive path for a missed notification.
			mark_unsynced(index);
			watchdog_by_index_.erase(index);
			it = active_by_index_.erase(it);
			continue;
		}

		sim_.set_position(index, node->get_global_position());
		++it;
	}
}

bool BubbleLODManager::resolve_focus(Vector3 &r_focus) const {
	if (!player_path_.is_empty()) {
		Node *node = get_node_or_null(player_path_);
		Node3D *node3d = Object::cast_to<Node3D>(node);
		if (node3d != nullptr) {
			r_focus = node3d->get_global_position();
			return true;
		}
	}
	if (has_debug_focus_) {
		r_focus = debug_focus_;
		return true;
	}
	return false;
}

void BubbleLODManager::run_tick(float p_delta) {
	if (ticking_) {
		// Signals are synchronous: a handler calling debug_force_tick() must
		// not re-enter this function while the scratch vectors are in use.
		return;
	}
	ticking_ = true;

	const std::chrono::steady_clock::time_point tick_start = std::chrono::steady_clock::now();
	activations_last_tick_ = 0;
	deactivations_last_tick_ = 0;

	// A configured player that was resolvable and has now vanished is a focus
	// loss: freeze everything and emit once. A player that was never valid
	// (e.g. a bad path at startup) does not spam the signal.
	bool focus_lost_now = false;
	if (!player_path_.is_empty()) {
		Node *player_node = get_node_or_null(player_path_);
		if (Object::cast_to<Node3D>(player_node) != nullptr) {
			player_focus_was_valid_ = true;
		} else if (player_focus_was_valid_) {
			player_focus_was_valid_ = false;
			focus_lost_now = true;
		}
	}

	// 1. Far-field kinematics. FROZEN slots are the only ones integrated; ACTIVE
	// and UNSYNCED slots are driven by gameplay (or intentionally untouched).
#if BUBBLE_LOD_ACTIVE_PROFILE == BUBBLE_LOD_PROFILE_RUSTCORE
	BUBBLE_LOD_CALL_RUST(
			sim_.position_data(),
			sim_.velocity_data(),
			sim_.state_data(),
			static_cast<uint64_t>(sim_.state_count()),
			p_delta);
#else
	{
		const uint32_t capacity = sim_.capacity();
		float *positions = sim_.position_data();
		const float *velocities = sim_.velocity_data();
		const uint8_t *states = sim_.state_data();
		for (uint32_t i = 0; i < capacity; ++i) {
			if (states[i] != SimState::STATE_FROZEN) {
				continue;
			}
			const size_t base = static_cast<size_t>(i) * 3u;
			positions[base + 0] += velocities[base + 0] * p_delta;
			positions[base + 1] += velocities[base + 1] * p_delta;
			positions[base + 2] += velocities[base + 2] * p_delta;
		}
	}
#endif

	if (focus_lost_now) {
		freeze_all_active();
		hide_far_visuals();
		emit_signal("focus_lost");
		const std::chrono::steady_clock::time_point tick_end = std::chrono::steady_clock::now();
		sim_ms_last_tick_ = std::chrono::duration<float, std::milli>(tick_end - tick_start).count();
		ticking_ = false;
		return;
	}

	// 2. Resolve the focus. Without one, transitions are skipped but far-field
	// kinematics still advance.
	Vector3 focus;
	if (!resolve_focus(focus)) {
		hide_far_visuals();
		const std::chrono::steady_clock::time_point tick_end = std::chrono::steady_clock::now();
		sim_ms_last_tick_ = std::chrono::duration<float, std::milli>(tick_end - tick_start).count();
		ticking_ = false;
		return;
	}

	// 3. Deactivate pass: ACTIVE -> FROZEN when beyond the deactivate radius.
	deactivate_scratch_.clear();
	for (const auto &entry : active_by_index_) {
		deactivate_scratch_.push_back(entry.first);
	}

	const double deactivate_sq = deactivate_radius_ * deactivate_radius_;
	for (uint32_t index : deactivate_scratch_) {
		if (index >= sim_.capacity() || sim_.state(index) != SimState::STATE_ACTIVE) {
			continue;
		}

		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(sim_.meta(index).node_oid));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node == nullptr) {
			mark_unsynced(index);
			active_by_index_.erase(index);
			continue;
		}

		const double dist_sq = distance_squared(sim_.get_position(index), focus);
		if (dist_sq <= deactivate_sq) {
			continue;
		}

		// Read back the live node state before parking it.
		sim_.set_position(index, node->get_global_position());
		sim_.meta(index).rot_y = static_cast<float>(node->get_global_rotation().y);

		disconnect_watchdog(index, node);
		release_node(index, node);

		sim_.set_state(index, SimState::STATE_FROZEN);
		active_by_index_.erase(index);

		emit_signal("entity_deactivated",
				static_cast<int64_t>(index),
				static_cast<int64_t>(sim_.generation_for(index)));
		++deactivations_last_tick_;
	}

	// 4. Activate pass: FROZEN/UNSYNCED -> ACTIVE, nearest first, budgeted.
	activation_scratch_.clear();
	const double activate_sq = activate_radius_ * activate_radius_;
	const uint32_t capacity = sim_.capacity();
	const uint8_t *states = sim_.state_data();
	for (uint32_t i = 0; i < capacity; ++i) {
		const uint8_t state = states[i];
		if (state != SimState::STATE_FROZEN && state != SimState::STATE_UNSYNCED) {
			continue;
		}
		const double dist_sq = distance_squared(sim_.get_position(i), focus);
		if (dist_sq > activate_sq) {
			continue;
		}
		ActivationCandidate candidate;
		candidate.index = i;
		candidate.spawn_serial = sim_.spawn_serial_for(i);
		candidate.distance_sq = static_cast<float>(dist_sq);
		activation_scratch_.push_back(candidate);
	}

	std::sort(activation_scratch_.begin(), activation_scratch_.end(),
			[](const ActivationCandidate &p_a, const ActivationCandidate &p_b) {
				if (p_a.distance_sq != p_b.distance_sq) {
					return p_a.distance_sq < p_b.distance_sq;
				}
				// Equal distance: oldest spawn wins, so activation order is
				// stable regardless of which recycled slot was used.
				if (p_a.spawn_serial != p_b.spawn_serial) {
					return p_a.spawn_serial < p_b.spawn_serial;
				}
				return p_a.index < p_b.index;
			});

	exhausted_scratch_.clear();
	int activated = 0;
	for (const ActivationCandidate &candidate : activation_scratch_) {
		if (activated >= spawn_budget_per_frame_) {
			break;
		}

		// A synchronous signal handler may have despawned or deactivated this
		// slot since the candidate list was built.
		const uint8_t candidate_state = sim_.state(candidate.index);
		if (candidate_state != SimState::STATE_FROZEN && candidate_state != SimState::STATE_UNSYNCED) {
			continue;
		}

		const uint32_t archetype_id = sim_.meta(candidate.index).archetype_id;
		bool exhausted = false;
		Node3D *node = acquire_node(archetype_id, exhausted);
		if (node == nullptr) {
			if (exhausted) {
				bool already_reported = false;
				for (uint32_t reported : exhausted_scratch_) {
					if (reported == archetype_id) {
						already_reported = true;
						break;
					}
				}
				if (!already_reported) {
					exhausted_scratch_.push_back(archetype_id);
					emit_signal("pool_exhausted", sim_.archetype_name(archetype_id));
				}
			}
			continue;
		}

		activate_index(candidate.index, node);
		++activated;
	}

	update_far_visuals(focus);

	const std::chrono::steady_clock::time_point tick_end = std::chrono::steady_clock::now();
	sim_ms_last_tick_ = std::chrono::duration<float, std::milli>(tick_end - tick_start).count();
	ticking_ = false;
}

void BubbleLODManager::_physics_process(double p_delta) {
	if (shutting_down_) {
		return;
	}

	// Time policy: frozen entities stop with the rest of the game unless the
	// user explicitly opts into background simulation. debug_force_tick()
	// bypasses this and always runs.
	if (!simulate_when_paused_) {
		const SceneTree *tree = get_tree();
		if (tree != nullptr && tree->is_paused()) {
			return;
		}
		Engine *engine = Engine::get_singleton();
		if (engine != nullptr && engine->get_time_scale() == 0.0) {
			return;
		}
	}

	// Pull only: active nodes are authoritative for their position while they
	// exist. The manager never writes to active node transforms per frame.
	pull_active_positions();

	const double hz = (sim_tick_hz_ < 1.0) ? 1.0 : sim_tick_hz_;
	const double period = 1.0 / hz;
	accumulator_ += p_delta;

	int steps = 0;
	while (accumulator_ >= period && steps < 4) {
		accumulator_ -= period;
		run_tick(static_cast<float>(period));
		++steps;
	}

	// Avoid a spiral of death after a long stall.
	if (accumulator_ > period * 4.0) {
		accumulator_ = 0.0;
	}
}

int64_t BubbleLODManager::spawn(const StringName &p_archetype, const Vector3 &p_position, double p_rotation_y) {
	const int archetype_id = sim_.find_archetype_id(p_archetype);
	if (archetype_id < 0) {
		ERR_PRINT("bubble_lod: spawn() called with an unregistered archetype.");
		return 0;
	}
	return sim_.spawn(static_cast<uint32_t>(archetype_id), p_position, Vector3(), static_cast<float>(p_rotation_y));
}

bool BubbleLODManager::despawn(int64_t p_handle) {
	const int index = sim_.validate_handle(p_handle);
	if (index < 0) {
		return false;
	}

	const uint32_t i = static_cast<uint32_t>(index);
	if (sim_.state(i) == SimState::STATE_ACTIVE) {
		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(sim_.meta(i).node_oid));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node != nullptr) {
			disconnect_watchdog(i, node);
			release_node(i, node);
		} else {
			watchdog_by_index_.erase(i);
		}
		active_by_index_.erase(i);
	} else {
		watchdog_by_index_.erase(i);
		active_by_index_.erase(i);
	}

	return sim_.despawn_by_index(i);
}

Dictionary BubbleLODManager::get_state(int64_t p_handle) const {
	Dictionary result;
	const int index = sim_.validate_handle(p_handle);
	if (index < 0) {
		return result;
	}

	const uint32_t i = static_cast<uint32_t>(index);
	const SimState::ColdMeta &meta = sim_.meta(i);

	result["position"] = sim_.get_position(i);
	result["velocity"] = sim_.get_velocity(i);
	result["health"] = static_cast<int64_t>(meta.health);
	result["archetype"] = sim_.archetype_name(meta.archetype_id);
	result["state"] = state_to_string(meta.state);
	result["index"] = static_cast<int64_t>(i);
	result["generation"] = static_cast<int64_t>(sim_.generation_for(i));
	result["handle"] = p_handle;
	return result;
}

bool BubbleLODManager::set_entity_velocity(int64_t p_handle, const Vector3 &p_velocity) {
	const int index = sim_.validate_handle(p_handle);
	if (index < 0) {
		return false;
	}
	// While a node is ACTIVE its transform is authoritative and this velocity
	// is not integrated; it takes effect when the entity freezes again.
	sim_.set_velocity(static_cast<uint32_t>(index), p_velocity);
	return true;
}

Array BubbleLODManager::query_radius(const Vector3 &p_center, double p_radius) const {
	Array result;
	if (p_radius < 0.0) {
		return result;
	}

	const double radius_sq = p_radius * p_radius;
	const uint32_t capacity = sim_.capacity();
	for (uint32_t i = 0; i < capacity; ++i) {
		if (sim_.state(i) == SimState::STATE_FREE) {
			continue;
		}
		if (distance_squared(sim_.get_position(i), p_center) <= radius_sq) {
			result.push_back(sim_.handle_for(i));
		}
	}
	return result;
}

Dictionary BubbleLODManager::debug_stats() const {
	Dictionary result;

	int active = 0;
	int frozen = 0;
	int unsynced = 0;
	const uint32_t capacity = sim_.capacity();
	for (uint32_t i = 0; i < capacity; ++i) {
		switch (sim_.state(i)) {
			case SimState::STATE_ACTIVE:
				++active;
				break;
			case SimState::STATE_FROZEN:
				++frozen;
				break;
			case SimState::STATE_UNSYNCED:
				++unsynced;
				break;
			default:
				break;
		}
	}

	result["active"] = static_cast<int64_t>(active);
	result["frozen"] = static_cast<int64_t>(frozen);
	result["unsynced"] = static_cast<int64_t>(unsynced);
	int64_t far_visual = 0;
	for (const auto &entry : archetypes_) {
		far_visual += static_cast<int64_t>(entry.second.far_indices.size());
	}
	result["far_visual"] = far_visual;
	result["total"] = static_cast<int64_t>(sim_.alive_count());
	result["activations_last_tick"] = static_cast<int64_t>(activations_last_tick_);
	result["deactivations_last_tick"] = static_cast<int64_t>(deactivations_last_tick_);
	result["sim_ms_last_tick"] = static_cast<double>(sim_ms_last_tick_);

	Dictionary pool_free;
	for (const auto &entry : archetypes_) {
		pool_free[sim_.archetype_name(entry.first)] = static_cast<int64_t>(entry.second.pool.size());
	}
	result["pool_free"] = pool_free;

	return result;
}

void BubbleLODManager::debug_set_focus(const Vector3 &p_position) {
	debug_focus_ = p_position;
	has_debug_focus_ = true;
}

void BubbleLODManager::debug_force_tick(double p_delta) {
	run_tick(static_cast<float>(p_delta));
}

Error BubbleLODManager::save_world(const String &p_path) {
	if (p_path.is_empty()) {
		return ERR_INVALID_PARAMETER;
	}

	// Active node transforms are authoritative; write them back before the
	// snapshot so a save taken mid-bubble preserves the visible positions.
	sync_active_for_save();
	const PackedByteArray blob = sim_.serialize(true);
	if (blob.is_empty()) {
		return ERR_OUT_OF_MEMORY;
	}

	// Write to a sibling temp file and rename it into place. A crash or a full
	// disk leaves the previous save intact; the target is only replaced after
	// the new snapshot has been flushed and closed.
	const String temp_path = p_path + String(".tmp");
	Ref<FileAccess> file = FileAccess::open(temp_path, FileAccess::WRITE);
	if (file.is_null()) {
		const Error open_error = FileAccess::get_open_error();
		return open_error == OK ? ERR_FILE_CANT_OPEN : open_error;
	}
	file->store_buffer(reinterpret_cast<const uint8_t *>(blob.ptr()), static_cast<uint64_t>(blob.size()));
	file->flush();
	const Error write_error = file->get_error();
	file->close();
	if (write_error != OK) {
		DirAccess::remove_absolute(ProjectSettings::get_singleton()->globalize_path(temp_path));
		return ERR_FILE_CANT_WRITE;
	}

	const Error rename_error = DirAccess::rename_absolute(
			ProjectSettings::get_singleton()->globalize_path(temp_path),
			ProjectSettings::get_singleton()->globalize_path(p_path));
	if (rename_error != OK) {
		DirAccess::remove_absolute(ProjectSettings::get_singleton()->globalize_path(temp_path));
		return ERR_FILE_CANT_WRITE;
	}
	return OK;
}

Error BubbleLODManager::load_world(const String &p_path) {
	if (p_path.is_empty()) {
		return ERR_INVALID_PARAMETER;
	}

	Ref<FileAccess> file = FileAccess::open(p_path, FileAccess::READ);
	if (file.is_null()) {
		const Error open_error = FileAccess::get_open_error();
		return open_error == OK ? ERR_FILE_CANT_OPEN : open_error;
	}

	const uint64_t length = file->get_length();
	if (length == 0 || length > MAX_SAVE_BYTES) {
		file->close();
		return ERR_FILE_CORRUPT;
	}

	PackedByteArray bytes;
	if (bytes.resize(static_cast<int64_t>(length)) != OK) {
		file->close();
		return ERR_OUT_OF_MEMORY;
	}
	const uint64_t read = file->get_buffer(bytes.ptrw(), length);
	const Error read_error = file->get_error();
	file->close();
	if (read != length || read_error != OK) {
		return ERR_FILE_CANT_READ;
	}

	// Parse into a scratch world first: a corrupt file must not destroy the
	// currently running simulation.
	SimState loaded;
	const Error parse_error = loaded.deserialize(bytes);
	if (parse_error != OK) {
		ERR_PRINT("bubble_lod: load_world() rejected the snapshot.");
		return parse_error;
	}

	// The runtime archetype set must match exactly: every registered scene is
	// needed to instantiate entities later, and unknown names have no scene.
	if (loaded.archetype_count() != archetypes_.size()) {
		ERR_PRINT("bubble_lod: load_world() archetype set does not match the registered archetypes.");
		return ERR_INVALID_DATA;
	}
	for (const auto &entry : archetypes_) {
		if (loaded.find_archetype_id(entry.second.name) < 0) {
			ERR_PRINT("bubble_lod: load_world() is missing registered archetype '" + String(entry.second.name) + "'.");
			return ERR_INVALID_DATA;
		}
	}

	// Commit. Existing active nodes are parked back into their pools using the
	// old slot metadata, then the loaded snapshot replaces SimState. Loaded
	// ACTIVE slots were converted to FROZEN by deserialize(), so no node can
	// outlive a slot it does not own.
	clear_world();
	sim_ = std::move(loaded);

	std::unordered_map<uint32_t, ArchetypeRuntime> remapped;
	remapped.reserve(archetypes_.size());
	for (auto &entry : archetypes_) {
		ArchetypeRuntime runtime = std::move(entry.second);
		const int new_id = sim_.find_archetype_id(runtime.name);
		if (new_id < 0) {
			// Pre-validated above; fail closed if the invariant ever breaks.
			ERR_PRINT("bubble_lod: load_world() lost an archetype while remapping.");
			continue;
		}
		runtime.id = static_cast<uint32_t>(new_id);
		remapped[runtime.id] = std::move(runtime);
	}
	archetypes_ = std::move(remapped);
	return OK;
}

void BubbleLODManager::sync_active_for_save() {
	for (const auto &entry : active_by_index_) {
		const uint32_t index = entry.first;
		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(sim_.meta(index).node_oid));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node == nullptr) {
			continue;
		}
		sim_.set_position(index, node->get_global_position());
		sim_.meta(index).rot_y = static_cast<float>(node->get_global_rotation().y);
	}
}

void BubbleLODManager::freeze_all_active() {
	deactivate_scratch_.clear();
	deactivate_scratch_.reserve(active_by_index_.size());
	for (const auto &entry : active_by_index_) {
		deactivate_scratch_.push_back(entry.first);
	}

	for (uint32_t index : deactivate_scratch_) {
		if (index >= sim_.capacity() || sim_.state(index) != SimState::STATE_ACTIVE) {
			continue;
		}
		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(sim_.meta(index).node_oid));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node == nullptr) {
			mark_unsynced(index);
			active_by_index_.erase(index);
			continue;
		}

		sim_.set_position(index, node->get_global_position());
		sim_.meta(index).rot_y = static_cast<float>(node->get_global_rotation().y);
		disconnect_watchdog(index, node);
		release_node(index, node);
		sim_.set_state(index, SimState::STATE_FROZEN);
		active_by_index_.erase(index);
		emit_signal("entity_deactivated",
				static_cast<int64_t>(index),
				static_cast<int64_t>(sim_.generation_for(index)));
		++deactivations_last_tick_;
	}
	deactivate_scratch_.clear();
}

void BubbleLODManager::clear_world() {
	hide_far_visuals();
	for (const auto &entry : active_by_index_) {
		const uint32_t index = entry.first;
		Object *object = ObjectDB::get_instance(static_cast<uint64_t>(sim_.meta(index).node_oid));
		Node3D *node = Object::cast_to<Node3D>(object);
		if (node != nullptr) {
			disconnect_watchdog(index, node);
			release_node(index, node);
		}
	}
	active_by_index_.clear();
	watchdog_by_index_.clear();
	sim_.reset();
	accumulator_ = 0.0;
	activations_last_tick_ = 0;
	deactivations_last_tick_ = 0;
	sim_ms_last_tick_ = 0.0f;
}

void BubbleLODManager::_on_node_tree_exiting(int64_t p_index, int64_t p_generation) {
	if (shutting_down_ || despawn_in_progress_) {
		return;
	}
	if (p_index < 0) {
		return;
	}

	const uint64_t index64 = static_cast<uint64_t>(p_index);
	if (index64 >= sim_.capacity()) {
		return;
	}

	const uint32_t index = static_cast<uint32_t>(index64);
	if (static_cast<uint64_t>(p_generation) != sim_.generation_for(index)) {
		return;
	}
	if (sim_.state(index) != SimState::STATE_ACTIVE) {
		return;
	}

	// External deletion: never write back to the freed node, and never emit
	// entity_deactivated. The entity becomes UNSYNCED and can be re-activated
	// with a fresh pooled node if the focus is still inside the bubble.
	mark_unsynced(index);
	active_by_index_.erase(index);
	watchdog_by_index_.erase(index);
}

} // namespace godot
