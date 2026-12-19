#include "bubble_lod_manager.h"

#include "bubble_lod_config.h"

#include <algorithm>
#include <chrono>
#include <cmath>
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
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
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

bool is_finite_vector(const Vector3 &p_value) {
	return std::isfinite(static_cast<double>(p_value.x)) &&
			std::isfinite(static_cast<double>(p_value.y)) &&
			std::isfinite(static_cast<double>(p_value.z));
}

double distance_squared(const Vector3 &p_a, const Vector3 &p_b) {
	const double dx = static_cast<double>(p_a.x) - static_cast<double>(p_b.x);
	const double dy = static_cast<double>(p_a.y) - static_cast<double>(p_b.y);
	const double dz = static_cast<double>(p_a.z) - static_cast<double>(p_b.z);
	return dx * dx + dy * dy + dz * dz;
}

// Shared far-band membership predicate for full rebuilds, incremental scans
// and debug invariant validation. Positive inclusion checks ensure NaN/inf
// positions, focus values or slot yaw are excluded consistently instead of
// passing exclusion-style comparisons (NaN <= x / NaN > x are both false) and
// causing full-rebuild/incremental disagreement or permanent rebuild loops.
bool far_band_contains(const Vector3 &p_position, float p_rot_y, const Vector3 &p_focus,
		double p_activate_sq, double p_far_sq) {
	if (!std::isfinite(static_cast<double>(p_rot_y))) {
		return false;
	}
	const double dist_sq = distance_squared(p_position, p_focus);
	if (!std::isfinite(dist_sq)) {
		return false;
	}
	return dist_sq > p_activate_sq && dist_sq <= p_far_sq;
}

using StageClock = std::chrono::steady_clock;

double stage_elapsed_ms(StageClock::time_point p_start) {
	return std::chrono::duration<double, std::milli>(StageClock::now() - p_start).count();
}

// Entity payloads are persisted with var_to_bytes()/bytes_to_var() and must
// be data-only Variants. var_to_bytes() turns Objects into EncodedObjectAsID
// placeholders (never the object), Callable/Signal/RID keep instance
// references, and cyclic containers fail to encode; none of those are stable
// saved state. Validate recursively (depth- and node-bounded) so
// set_entity_payload(), capture hooks, save_world() and load_world() all
// enforce the same contract.
constexpr int MAX_PAYLOAD_DEPTH = 64;
constexpr int MAX_PAYLOAD_VALUES = 1000000;

bool is_data_only_payload(const Variant &p_value, int p_depth, int &r_budget) {
	if (p_depth > MAX_PAYLOAD_DEPTH || --r_budget < 0) {
		return false;
	}
	switch (p_value.get_type()) {
		case Variant::NIL:
		case Variant::BOOL:
		case Variant::INT:
		case Variant::FLOAT:
		case Variant::STRING:
		case Variant::VECTOR2:
		case Variant::VECTOR2I:
		case Variant::RECT2:
		case Variant::RECT2I:
		case Variant::VECTOR3:
		case Variant::VECTOR3I:
		case Variant::TRANSFORM2D:
		case Variant::VECTOR4:
		case Variant::VECTOR4I:
		case Variant::PLANE:
		case Variant::QUATERNION:
		case Variant::AABB:
		case Variant::BASIS:
		case Variant::TRANSFORM3D:
		case Variant::PROJECTION:
		case Variant::COLOR:
		case Variant::STRING_NAME:
		case Variant::NODE_PATH:
		case Variant::PACKED_BYTE_ARRAY:
		case Variant::PACKED_INT32_ARRAY:
		case Variant::PACKED_INT64_ARRAY:
		case Variant::PACKED_FLOAT32_ARRAY:
		case Variant::PACKED_FLOAT64_ARRAY:
		case Variant::PACKED_STRING_ARRAY:
		case Variant::PACKED_VECTOR2_ARRAY:
		case Variant::PACKED_VECTOR3_ARRAY:
		case Variant::PACKED_COLOR_ARRAY:
		case Variant::PACKED_VECTOR4_ARRAY:
			return true;
		case Variant::ARRAY: {
			const Array array = p_value;
			const int64_t size = array.size();
			if (size > r_budget) {
				return false;
			}
			for (int64_t i = 0; i < size; ++i) {
				if (!is_data_only_payload(array[i], p_depth + 1, r_budget)) {
					return false;
				}
			}
			return true;
		}
		case Variant::DICTIONARY: {
			const Dictionary dictionary = p_value;
			const int64_t size = dictionary.size();
			if (size > r_budget) {
				return false;
			}
			const Array keys = dictionary.keys();
			if (keys.size() != size) {
				return false;
			}
			for (int64_t i = 0; i < size; ++i) {
				const Variant &key = keys[i];
				if (!is_data_only_payload(key, p_depth + 1, r_budget)) {
					return false;
				}
				// const operator[] returns the stored value without inserting.
				if (!is_data_only_payload(dictionary[key], p_depth + 1, r_budget)) {
					return false;
				}
			}
			return true;
		}
		default:
			// RID, OBJECT (including EncodedObjectAsID), CALLABLE, SIGNAL.
			return false;
	}
}

bool is_data_only_payload(const Variant &p_value) {
	int budget = MAX_PAYLOAD_VALUES;
	return is_data_only_payload(p_value, 0, budget);
}

// Sanity limit for load_world(); a 4M-slot world is ~250 MB of planes and
// slabs, so anything larger is almost certainly a corrupt length field.
constexpr uint64_t MAX_SAVE_BYTES = 512ull * 1024ull * 1024ull;

// Bounded conservative bounds growth: dirty updates only expand a layer's raw
// AABB. After this many dirty-update ticks (or when the conservative diagonal
// exceeds the exact rebuild reference by the growth factor), the next tick
// falls back to the full rebuild path to recompute exact bounds and reset the
// growth tracker. These are simulation-tick counts, not wall time.
constexpr uint32_t FAR_BOUNDS_MAX_DIRTY_UPDATES = 600;
constexpr double FAR_BOUNDS_DIAGONAL_GROWTH_FACTOR = 2.0;

bool validate_proxy_source_path(const NodePath &p_path, String &r_reason) {
	if (p_path.is_empty()) {
		r_reason = "path is empty";
		return false;
	}
	if (p_path.is_absolute()) {
		r_reason = "path must be relative to the archetype scene root";
		return false;
	}
	if (p_path.get_subname_count() > 0) {
		r_reason = "path must not contain subnames";
		return false;
	}
	for (int64_t i = 0; i < p_path.get_name_count(); ++i) {
		if (String(p_path.get_name(i)) == "..") {
			r_reason = "path must not contain parent traversal '..'";
			return false;
		}
	}
	return true;
}

bool validate_proxy_bounds(const Ref<Mesh> &p_mesh, String &r_reason) {
	const AABB aabb = p_mesh->get_aabb();
	const Vector3 position = aabb.position;
	const Vector3 size = aabb.size;
	const bool finite = std::isfinite(static_cast<double>(position.x)) &&
			std::isfinite(static_cast<double>(position.y)) &&
			std::isfinite(static_cast<double>(position.z)) &&
			std::isfinite(static_cast<double>(size.x)) &&
			std::isfinite(static_cast<double>(size.y)) &&
			std::isfinite(static_cast<double>(size.z));
	if (!finite) {
		r_reason = "proxy AABB position/size contains a non-finite value";
		return false;
	}
	if (size.x < 0.0f || size.y < 0.0f || size.z < 0.0f) {
		r_reason = "proxy AABB size has a negative component";
		return false;
	}
	// Zero-thickness planar (and line) proxies are valid; a completely
	// zero-extent point bounds (Godot clamps degenerate AABBs to ~1e-5) is not
	// meaningful renderable geometry.
	constexpr real_t MIN_PROXY_EXTENT = 0.0001f;
	if (std::max(size.x, std::max(size.y, size.z)) <= MIN_PROXY_EXTENT) {
		r_reason = "proxy AABB has no meaningful extent (all axes <= 0.0001)";
		return false;
	}
	return true;
}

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
	entity_payloads_.clear();
}

void BubbleLODManager::set_activate_radius(double p_radius) {
	activate_radius_ = (p_radius < 0.0) ? 0.0 : p_radius;
	if (deactivate_radius_ < activate_radius_) {
		deactivate_radius_ = activate_radius_;
	}
	// The far band lower bound is activate_radius; membership must rebuild on
	// the next tick (active transitions also invalidate through their paths).
	invalidate_far_full();
}

void BubbleLODManager::set_deactivate_radius(double p_radius) {
	deactivate_radius_ = (p_radius < activate_radius_) ? activate_radius_ : p_radius;
	invalidate_far_full();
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
	invalidate_far_full();
	if (far_visual_radius_ <= activate_radius_) {
		hide_far_visuals_if_needed(false);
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

	ClassDB::bind_method(D_METHOD("register_archetype", "name", "scene", "pool_size", "far_proxies"),
			&BubbleLODManager::register_archetype, DEFVAL(Dictionary()));
	ClassDB::bind_method(D_METHOD("spawn", "archetype", "position", "rotation_y"), &BubbleLODManager::spawn);
	ClassDB::bind_method(D_METHOD("despawn", "handle"), &BubbleLODManager::despawn);
	ClassDB::bind_method(D_METHOD("get_state", "handle"), &BubbleLODManager::get_state);
	ClassDB::bind_method(D_METHOD("set_entity_velocity", "handle", "velocity"), &BubbleLODManager::set_entity_velocity);
	ClassDB::bind_method(D_METHOD("set_entity_payload", "handle", "payload"), &BubbleLODManager::set_entity_payload);
	ClassDB::bind_method(D_METHOD("get_entity_payload", "handle"), &BubbleLODManager::get_entity_payload);
	ClassDB::bind_method(D_METHOD("query_radius", "center", "radius"), &BubbleLODManager::query_radius);
	ClassDB::bind_method(D_METHOD("debug_stats"), &BubbleLODManager::debug_stats);
	ClassDB::bind_method(D_METHOD("debug_set_focus", "position"), &BubbleLODManager::debug_set_focus);
	ClassDB::bind_method(D_METHOD("debug_force_tick", "delta"), &BubbleLODManager::debug_force_tick);
	ClassDB::bind_method(D_METHOD("set_profiling_enabled", "enabled"), &BubbleLODManager::set_profiling_enabled);
	ClassDB::bind_method(D_METHOD("is_profiling_enabled"), &BubbleLODManager::is_profiling_enabled);
	ClassDB::bind_method(D_METHOD("get_stage_profile"), &BubbleLODManager::get_stage_profile);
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
	Node *root = Object::cast_to<Node>(ObjectDB::get_instance(static_cast<uint64_t>(pool_root_id_)));
	if (root != nullptr && root->is_queued_for_deletion()) {
		root = nullptr;
	}
	if (root != nullptr) {
		if (root->get_parent() != this) {
			if (root->get_parent() != nullptr) {
				root->reparent(this, false);
			} else {
				add_child(root);
			}
		}
		return root;
	}

	Node *replacement = memnew(Node);
	replacement->set_name("PoolRoot");
	add_child(replacement);
	pool_root_id_ = ObjectID(replacement->get_instance_id());
	return replacement;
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

void BubbleLODManager::register_archetype(const StringName &p_name, const Ref<PackedScene> &p_scene, int p_pool_size,
		const Dictionary &p_far_proxies) {
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: register_archetype() cannot be called from a state hook.");
		return;
	}
	if (p_name.is_empty()) {
		ERR_PRINT("bubble_lod: register_archetype() called with an empty name.");
		return;
	}
	if (p_scene.is_null()) {
		ERR_PRINT("bubble_lod: register_archetype() called with a null PackedScene.");
		return;
	}

	// Archetype scenes and their proxy configuration are immutable once
	// registered. Re-registering the same scene with the same normalized proxy
	// configuration is an idempotent no-op; different configuration is
	// rejected instead of silently ignoring the second call.
	const int existing_id = sim_.find_archetype_id(p_name);
	if (existing_id >= 0) {
		auto existing = archetypes_.find(static_cast<uint32_t>(existing_id));
		if (existing == archetypes_.end()) {
			ERR_PRINT("bubble_lod: register_archetype() found an archetype name without runtime state.");
			return;
		}
		if (!(existing->second.scene == p_scene)) {
			ERR_PRINT("bubble_lod: register_archetype() rejected replacing the scene for existing archetype '" +
					String(p_name) + "'; choose a new archetype name.");
			return;
		}
		bool existing_has_proxies = false;
		for (const auto &layer : existing->second.far_layers) {
			if (layer.proxy_mesh.is_valid()) {
				existing_has_proxies = true;
				break;
			}
		}
		if (p_far_proxies.is_empty() && !existing_has_proxies) {
			return;
		}
		if (p_far_proxies.is_empty()) {
			ERR_PRINT("bubble_lod: register_archetype() rejected changing the far-visual proxy configuration for existing archetype '" +
					String(p_name) + "'; omit or match the original proxy dictionary, or choose a new archetype name.");
			return;
		}
		// Validate the supplied configuration with the same rules as a fresh
		// registration before comparing it against the stored runtime layers.
		Node3D *probe = instantiate_archetype(existing->second);
		if (probe == nullptr) {
			return;
		}
		ArchetypeRuntime probe_runtime;
		probe_runtime.name = existing->second.name;
		probe_runtime.scene = p_scene;
		const bool valid = extract_far_visual(probe_runtime, probe, p_far_proxies);
		memdelete(probe);
		if (!valid) {
			return;
		}
		bool same_config = existing->second.far_layers.size() == probe_runtime.far_layers.size();
		if (same_config) {
			for (size_t i = 0; i < existing->second.far_layers.size(); ++i) {
				const ArchetypeRuntime::FarLayer &a = existing->second.far_layers[i];
				const ArchetypeRuntime::FarLayer &b = probe_runtime.far_layers[i];
				if (String(a.source_path) != String(b.source_path) ||
						a.proxy_mesh.ptr() != b.proxy_mesh.ptr()) {
					same_config = false;
					break;
				}
			}
		}
		if (!same_config) {
			ERR_PRINT("bubble_lod: register_archetype() rejected changing the far-visual proxy configuration for existing archetype '" +
					String(p_name) + "'; choose a new archetype name.");
			return;
		}
		return;
	}

	// Validate the scene root and capture authored defaults before registering
	// the name, so an invalid scene or proxy map leaves no half-registered archetype.
	ArchetypeRuntime runtime;
	runtime.name = p_name;
	runtime.scene = p_scene;
	Node3D *first = instantiate_archetype(runtime);
	if (first == nullptr) {
		return;
	}

	runtime.baseline_transform = first->get_transform();
	runtime.baseline_yaw = runtime.baseline_transform.basis.get_euler().y;
	runtime.baseline_visible = first->is_visible();
	runtime.baseline_process_mode = static_cast<int32_t>(first->get_process_mode());
	if (!extract_far_visual(runtime, first, p_far_proxies)) {
		memdelete(first);
		return;
	}

	const int id = sim_.register_archetype_id(p_name);
	runtime.id = static_cast<uint32_t>(id);

	ensure_pool_root();

	const int count = (p_pool_size < 0) ? 0 : p_pool_size;
	if (count > 0) {
		park_node(first);
		reset_parked_transform(first, runtime);
		runtime.pool.push_back(ObjectID(first->get_instance_id()));
		for (int i = 1; i < count; ++i) {
			Node3D *node = instantiate_archetype(runtime);
			if (node == nullptr) {
				break;
			}
			park_node(node);
			reset_parked_transform(node, runtime);
			runtime.pool.push_back(ObjectID(node->get_instance_id()));
		}
	} else {
		// With pool_size 0 the probe still captured the baseline transform and
		// far-visual geometry/materials; it is not part of the pool.
		memdelete(first);
	}

	archetypes_[static_cast<uint32_t>(id)] = std::move(runtime);
	// A new archetype adds far layer configuration; force a membership rebuild.
	invalidate_far_full();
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

void BubbleLODManager::collect_far_layers(ArchetypeRuntime &r_archetype, Node *p_node, Node *p_root,
		const Transform3D &p_parent_transform, bool p_ancestors_visible,
		std::vector<MeshInstance3D *> &r_source_instances) {
	if (p_node == nullptr) {
		return;
	}

	bool visible = p_ancestors_visible;
	Transform3D transform = p_parent_transform;
	if (Node3D *node3d = Object::cast_to<Node3D>(p_node)) {
		if (!node3d->is_visible()) {
			visible = false;
		}
		if (p_node != p_root) {
			transform = p_parent_transform * node3d->get_transform();
		}
	}
	if (!visible) {
		return;
	}

	if (MeshInstance3D *mesh_instance = Object::cast_to<MeshInstance3D>(p_node)) {
		const Ref<Mesh> mesh = mesh_instance->get_mesh();
		if (!mesh.is_null()) {
			if (mesh_instance->get_skin().is_valid() || !mesh_instance->get_skeleton_path().is_empty()) {
				WARN_PRINT("bubble_lod: far-visual band uses the static mesh of a skinned MeshInstance3D; animated deformation is not represented.");
			}
			if (mesh_instance->get_blend_shape_count() > 0) {
				WARN_PRINT("bubble_lod: far-visual band uses the base mesh shape; blend-shape values are not represented.");
			}
			ArchetypeRuntime::FarLayer layer;
			// The root's own baseline transform is applied per entity, so a
			// mesh that is the archetype root contributes the identity here.
			layer.transform = transform;
			Ref<Material> material_override;
			Ref<Material> material_overlay;
			Ref<Mesh> final_mesh;
			if (!prepare_far_mesh(mesh, mesh, mesh_instance, false,
					material_override, material_overlay, final_mesh)) {
				ERR_PRINT("bubble_lod: failed to prepare a source far-visual layer.");
				return;
			}
			layer.mesh = final_mesh;
			layer.local_bounds = final_mesh->get_aabb();
			layer.material_override = material_override;
			layer.material_overlay = material_overlay;
			r_archetype.far_layers.push_back(std::move(layer));
			r_source_instances.push_back(mesh_instance);
		}
	}

	for (int32_t i = 0; i < p_node->get_child_count(); ++i) {
		collect_far_layers(r_archetype, p_node->get_child(i), p_root, transform, visible, r_source_instances);
	}
}

bool BubbleLODManager::prepare_far_mesh(const Ref<Mesh> &p_target_mesh, const Ref<Mesh> &p_source_mesh,
		const MeshInstance3D *p_source_instance, bool p_is_proxy,
		Ref<Material> &r_material_override, Ref<Material> &r_material_overlay, Ref<Mesh> &r_final_mesh) {
	r_material_override = Ref<Material>();
	r_material_overlay = p_source_instance->get_material_overlay();
	r_final_mesh = p_target_mesh;

	const int32_t surface_count = p_source_mesh->get_surface_count();
	if (surface_count <= 0) {
		return true;
	}

	std::vector<Ref<Material>> active_materials;
	active_materials.reserve(static_cast<size_t>(surface_count));
	bool target_matches_active = true;
	for (int32_t i = 0; i < surface_count; ++i) {
		Ref<Material> active = p_source_instance->get_active_material(i);
		active_materials.push_back(active);
		if (p_target_mesh->surface_get_material(i) != active) {
			target_matches_active = false;
		}
	}
	if (target_matches_active) {
		return true;
	}

	// A single valid material override represents every surface identically, so
	// keep the target mesh (source or authored proxy) and put the shared
	// material on the layer node. A null shared source material is not allowed
	// to fall through to a proxy's embedded material; it bakes/clears below.
	bool all_same = true;
	for (int32_t i = 1; i < surface_count; ++i) {
		if (active_materials[i] != active_materials[0]) {
			all_same = false;
			break;
		}
	}
	if (all_same && active_materials[0].is_valid()) {
		r_material_override = active_materials[0];
		return true;
	}

	// Different active materials per surface (or an all-null source material
	// against a proxy with embedded materials) cannot be expressed by one
	// material_override; bake/clear them on a private copy of the target mesh.
	Ref<Resource> duplicate = p_target_mesh->duplicate();
	Ref<Mesh> baked = duplicate;
	if (baked.is_null()) {
		if (p_is_proxy) {
			ERR_PRINT("bubble_lod: failed to duplicate a far-visual proxy mesh for material mapping.");
			return false;
		}
		ERR_PRINT("bubble_lod: failed to duplicate a far-visual mesh; using the unbaked mesh.");
		return true;
	}
	for (int32_t i = 0; i < surface_count; ++i) {
		baked->surface_set_material(i, active_materials[i]);
	}
	r_final_mesh = baked;
	return true;
}

bool BubbleLODManager::extract_far_visual(ArchetypeRuntime &r_archetype, Node *p_root, const Dictionary &p_far_proxies) {
	r_archetype.far_layers.clear();
	if (p_root == nullptr) {
		ERR_PRINT("bubble_lod: cannot extract far visuals without an archetype root.");
		return false;
	}
	std::vector<MeshInstance3D *> source_instances;
	collect_far_layers(r_archetype, p_root, p_root, Transform3D(), true, source_instances);
	if (r_archetype.far_layers.size() != source_instances.size()) {
		ERR_PRINT("bubble_lod: internal far-visual source/layer mismatch.");
		return false;
	}
	for (size_t i = 0; i < source_instances.size(); ++i) {
		r_archetype.far_layers[i].source_path = p_root->get_path_to(source_instances[i]);
	}
	if (p_far_proxies.is_empty()) {
		return true;
	}

	std::unordered_map<uint64_t, size_t> source_to_layer;
	source_to_layer.reserve(source_instances.size());
	for (size_t i = 0; i < source_instances.size(); ++i) {
		source_to_layer[static_cast<uint64_t>(source_instances[i]->get_instance_id())] = i;
	}
	std::vector<bool> assigned(source_instances.size(), false);
	const Array keys = p_far_proxies.keys();
	for (int64_t key_index = 0; key_index < keys.size(); ++key_index) {
		const Variant key_variant = keys[key_index];
		if (key_variant.get_type() != Variant::NODE_PATH) {
			ERR_PRINT("bubble_lod: far_proxies keys for archetype '" + String(r_archetype.name) +
					"' must be NodePath values relative to the archetype root.");
			return false;
		}
		const NodePath source_path = key_variant;
		String path_error;
		if (!validate_proxy_source_path(source_path, path_error)) {
			ERR_PRINT("bubble_lod: invalid far proxy path '" + String(source_path) + "' for archetype '" +
					String(r_archetype.name) + "': " + path_error + ".");
			return false;
		}
		const Variant value = p_far_proxies[key_variant];
		if (value.get_type() != Variant::OBJECT) {
			ERR_PRINT("bubble_lod: far proxy for path '" + String(source_path) + "' in archetype '" +
					String(r_archetype.name) + "' must be a non-null Mesh.");
			return false;
		}
		Object *object = value;
		Mesh *mesh_ptr = Object::cast_to<Mesh>(object);
		if (mesh_ptr == nullptr) {
			ERR_PRINT("bubble_lod: far proxy for path '" + String(source_path) + "' in archetype '" +
					String(r_archetype.name) + "' must be a Mesh resource.");
			return false;
		}
		const Ref<Mesh> proxy_mesh = Ref<Mesh>(mesh_ptr);

		Node *resolved = p_root->get_node_or_null(source_path);
		if (resolved == nullptr) {
			ERR_PRINT("bubble_lod: far proxy path '" + String(source_path) + "' does not resolve in archetype '" +
					String(r_archetype.name) + "'.");
			return false;
		}
		const auto found = source_to_layer.find(static_cast<uint64_t>(resolved->get_instance_id()));
		if (found == source_to_layer.end()) {
			ERR_PRINT("bubble_lod: far proxy path '" + String(source_path) + "' in archetype '" +
					String(r_archetype.name) + "' is not a visible static MeshInstance3D source layer (hidden or ineligible nodes cannot be mapped).");
			return false;
		}
		const size_t layer_index = found->second;
		if (assigned[layer_index]) {
			ERR_PRINT("bubble_lod: multiple far proxy paths resolve to the same source mesh in archetype '" +
					String(r_archetype.name) + "' ('" + String(source_path) + "').");
			return false;
		}
		MeshInstance3D *source_instance = source_instances[layer_index];
		const Ref<Mesh> source_mesh = source_instance->get_mesh();
		if (source_mesh.is_null()) {
			ERR_PRINT("bubble_lod: far proxy path '" + String(source_path) + "' source has no mesh.");
			return false;
		}
		const int32_t source_surface_count = source_mesh->get_surface_count();
		const int32_t proxy_surface_count = proxy_mesh->get_surface_count();
		if (source_surface_count <= 0 || proxy_surface_count <= 0 || proxy_surface_count != source_surface_count) {
			ERR_PRINT("bubble_lod: far proxy for path '" + String(source_path) + "' in archetype '" +
					String(r_archetype.name) + "' must have the same non-zero surface count as the source (" +
					String::num_int64(source_surface_count) + "), got " +
					String::num_int64(proxy_surface_count) + ".");
			return false;
		}
		String bounds_error;
		if (!validate_proxy_bounds(proxy_mesh, bounds_error)) {
			ERR_PRINT("bubble_lod: invalid far proxy bounds for path '" + String(source_path) +
					"' in archetype '" + String(r_archetype.name) + "': " + bounds_error + ".");
			return false;
		}
		Ref<Material> material_override;
		Ref<Material> material_overlay;
		Ref<Mesh> final_mesh;
		if (!prepare_far_mesh(proxy_mesh, source_mesh, source_instance, true,
				material_override, material_overlay, final_mesh)) {
			return false;
		}
		ArchetypeRuntime::FarLayer &layer = r_archetype.far_layers[layer_index];
		layer.proxy_mesh = proxy_mesh;
		layer.mesh = final_mesh;
		layer.local_bounds = final_mesh->get_aabb();
		layer.material_override = material_override;
		layer.material_overlay = material_overlay;
		assigned[layer_index] = true;
	}
	return true;
}

MultiMeshInstance3D *BubbleLODManager::far_layer_instance(const ArchetypeRuntime::FarLayer &p_layer) const {
	return Object::cast_to<MultiMeshInstance3D>(
			ObjectDB::get_instance(static_cast<uint64_t>(p_layer.instance_id)));
}

void BubbleLODManager::invalidate_far_full() {
	far_full_rebuild_ = true;
	far_membership_valid_ = false;
}

void BubbleLODManager::ensure_far_runtime_capacity() {
	const uint32_t cap = sim_.capacity();
	if (far_dense_index_.size() != cap) {
		far_dense_index_.resize(cap, -1);
	}
	const size_t old_moving_size = moving_slot_index_.size();
	if (old_moving_size != cap) {
		moving_slot_index_.resize(cap, -1);
		if (cap < old_moving_size) {
			// Capacity shrink only happens on world reset/load, which calls
			// reset_far_runtime_tracking(); keep this defensive for safety.
			std::vector<uint32_t> kept;
			kept.reserve(moving_slots_.size());
			for (uint32_t slot : moving_slots_) {
				if (slot < cap) {
					moving_slot_index_[slot] = static_cast<int32_t>(kept.size());
					kept.push_back(slot);
				}
			}
			moving_slots_ = std::move(kept);
		}
	}
}

void BubbleLODManager::clear_moving_slot(uint32_t p_index) {
	if (p_index >= moving_slot_index_.size()) {
		return;
	}
	const int32_t pos = moving_slot_index_[p_index];
	if (pos < 0) {
		return;
	}
	const size_t pos_size = static_cast<size_t>(pos);
	// Defensive validation: a corrupted/stale inverse index must never drive an
	// out-of-bounds swap-remove. Clear the mapping even if the vector entry
	// cannot be matched; later compaction retires any stale vector entry.
	if (pos_size < moving_slots_.size() && moving_slots_[pos_size] == p_index) {
		const size_t last_pos = moving_slots_.size() - 1;
		if (pos_size != last_pos) {
			const uint32_t last = moving_slots_[last_pos];
			moving_slots_[pos_size] = last;
			if (last < moving_slot_index_.size()) {
				moving_slot_index_[last] = static_cast<int32_t>(pos_size);
			}
		}
		moving_slots_.pop_back();
	}
	moving_slot_index_[p_index] = -1;
}

void BubbleLODManager::refresh_slot_moving(uint32_t p_index) {
	if (p_index >= sim_.capacity()) {
		return;
	}
	if (moving_slot_index_.size() != sim_.capacity()) {
		ensure_far_runtime_capacity();
	}
	bool should_move = false;
	if (sim_.state(p_index) == SimState::STATE_FROZEN) {
		const float *vel = sim_.velocity_data();
		const size_t base = static_cast<size_t>(p_index) * 3u;
		should_move = vel[base + 0] != 0.0f || vel[base + 1] != 0.0f || vel[base + 2] != 0.0f;
	}
	if (should_move) {
		if (moving_slot_index_[p_index] < 0) {
			moving_slot_index_[p_index] = static_cast<int32_t>(moving_slots_.size());
			moving_slots_.push_back(p_index);
		}
	} else {
		// During the post-integration window of a tick, a FROZEN slot that is
		// currently tracked may already have moved in this tick's integration.
		// Retire it only in update_far_visuals() (incremental scan or full
		// rebuild pruning) so that pending transform/membership work is never
		// silently discarded by a signal/callback velocity mutation.
		const bool defer_retirement = integration_completed_ &&
				moving_slot_index_[p_index] >= 0 &&
				sim_.state(p_index) == SimState::STATE_FROZEN;
		if (defer_retirement) {
			moving_retirement_pending_ = true;
		} else {
			clear_moving_slot(p_index);
		}
	}
}

bool BubbleLODManager::prune_moving_slots() {
	if (moving_slot_index_.size() != sim_.capacity()) {
		ensure_far_runtime_capacity();
	}
	const uint32_t cap = sim_.capacity();
	const uint8_t *states = sim_.state_data();
	const float *vel = sim_.velocity_data();
	const size_t old_count = moving_slots_.size();
	size_t write_pos = 0;
	bool changed = false;
	for (size_t read = 0; read < old_count; ++read) {
		const uint32_t index = moving_slots_[read];
		bool keep = false;
		if (index < cap && states[index] == SimState::STATE_FROZEN) {
			const size_t base = static_cast<size_t>(index) * 3u;
			keep = vel[base + 0] != 0.0f || vel[base + 1] != 0.0f || vel[base + 2] != 0.0f;
		}
		if (keep) {
			moving_slots_[write_pos] = index;
			if (index < moving_slot_index_.size()) {
				if (moving_slot_index_[index] != static_cast<int32_t>(write_pos)) {
					changed = true;
				}
				moving_slot_index_[index] = static_cast<int32_t>(write_pos);
			}
			if (write_pos != read) {
				changed = true;
			}
			++write_pos;
		} else {
			if (index < moving_slot_index_.size()) {
				moving_slot_index_[index] = -1;
			}
			changed = true;
		}
	}
	if (write_pos != old_count) {
		moving_slots_.resize(write_pos);
		changed = true;
	}
	moving_retirement_pending_ = false;
	return changed;
}

bool BubbleLODManager::validate_moving_slot_invariant() const {
	const uint32_t cap = sim_.capacity();
	if (moving_slot_index_.size() != cap) {
		return false;
	}
	const uint8_t *states = sim_.state_data();
	const float *vel = sim_.velocity_data();
	for (size_t pos = 0; pos < moving_slots_.size(); ++pos) {
		const uint32_t slot = moving_slots_[pos];
		if (slot >= cap) {
			return false;
		}
		if (moving_slot_index_[slot] != static_cast<int32_t>(pos)) {
			return false;
		}
		if (states[slot] != SimState::STATE_FROZEN) {
			return false;
		}
		const size_t base = static_cast<size_t>(slot) * 3u;
		if (vel[base + 0] == 0.0f && vel[base + 1] == 0.0f && vel[base + 2] == 0.0f) {
			return false;
		}
	}
	int64_t indexed_entries = 0;
	for (int32_t index : moving_slot_index_) {
		if (index >= 0) {
			++indexed_entries;
		}
	}
	return indexed_entries == static_cast<int64_t>(moving_slots_.size());
}

void BubbleLODManager::reset_far_runtime_tracking() {
	bool any_visible_layer = false;
	for (auto &entry : archetypes_) {
		entry.second.far_indices.clear();
		entry.second.dirty_far_indices.clear();
		for (auto &layer : entry.second.far_layers) {
			layer.bounds = AABB();
			layer.has_bounds = false;
			layer.exact_bounds_diagonal = 0.0;
			layer.dirty_bounds_updates = 0;
			// Runtime reset is the source of truth for hidden state: hide any
			// layer node that is actually visible (including one re-shown by a
			// release hook during clear_world) and skip calls on already-hidden
			// layers. This keeps far_visuals_hidden_ aligned with real nodes so
			// hide_far_visuals_if_needed() cannot leave stale geometry visible
			// after a world reset.
			MultiMeshInstance3D *instance = far_layer_instance(layer);
			if (instance != nullptr) {
				set_far_layer_visibility(instance, false, profiling_enabled_);
				if (instance->is_visible()) {
					any_visible_layer = true;
				}
			}
		}
	}
	const uint32_t cap = sim_.capacity();
	far_dense_index_.assign(cap, -1);
	moving_slot_index_.assign(cap, -1);
	moving_slots_.clear();
	if (cap > 0) {
		const uint8_t *states = sim_.state_data();
		const float *vel = sim_.velocity_data();
		for (uint32_t i = 0; i < cap; ++i) {
			if (states[i] != SimState::STATE_FROZEN) {
				continue;
			}
			const size_t base = static_cast<size_t>(i) * 3u;
			if (vel[base + 0] != 0.0f || vel[base + 1] != 0.0f || vel[base + 2] != 0.0f) {
				moving_slot_index_[i] = static_cast<int32_t>(moving_slots_.size());
				moving_slots_.push_back(i);
			}
		}
	}
	far_has_last_focus_ = false;
	far_visuals_hidden_ = !any_visible_layer;
	moving_retirement_pending_ = false;
	invalidate_far_full();
#ifdef DEBUG_ENABLED
	DEV_ASSERT(validate_moving_slot_invariant());
#endif
}

bool BubbleLODManager::validate_far_membership_invariant(const Vector3 &p_focus) const {
	const uint32_t cap = sim_.capacity();
	if (far_dense_index_.size() != cap) {
		return false;
	}
	int64_t positive_dense_entries = 0;
	for (uint32_t i = 0; i < cap; ++i) {
		if (far_dense_index_[i] >= 0) {
			++positive_dense_entries;
		}
	}
	const double activate_sq = activate_radius_ * activate_radius_;
	const double far_sq = far_visual_radius_ * far_visual_radius_;
	int64_t member_entries = 0;
	for (const auto &entry : archetypes_) {
		const ArchetypeRuntime &archetype = entry.second;
		if (archetype.far_indices.empty()) {
			continue;
		}
		if (archetype.far_layers.empty()) {
			return false;
		}
		for (size_t k = 0; k < archetype.far_indices.size(); ++k) {
			const uint32_t slot = archetype.far_indices[k];
			if (slot >= cap) {
				return false;
			}
			if (sim_.state(slot) != SimState::STATE_FROZEN) {
				return false;
			}
			if (sim_.meta(slot).archetype_id != entry.first) {
				return false;
			}
			if (far_dense_index_[slot] != static_cast<int32_t>(k)) {
				return false;
			}
			if (!far_band_contains(sim_.get_position(slot), sim_.meta(slot).rot_y, p_focus,
					activate_sq, far_sq)) {
				return false;
			}
			++member_entries;
		}
	}
	return member_entries == positive_dense_entries;
}

double BubbleLODManager::set_far_layer_visibility(MultiMeshInstance3D *p_instance, bool p_visible, bool p_profile) {
	if (p_instance == nullptr) {
		return 0.0;
	}
	const bool was_visible = p_instance->is_visible();
	if (was_visible == p_visible) {
		// Skip redundant visibility calls on layers already in the desired
		// state; real node visibility remains the source of truth.
		return 0.0;
	}
	if (!p_profile) {
		p_instance->set_visible(p_visible);
		return 0.0;
	}
	++prof_visibility_writes_;
	++prof_visibility_changes_;
	const StageClock::time_point start = StageClock::now();
	p_instance->set_visible(p_visible);
	const double elapsed = stage_elapsed_ms(start);
	prof_far_visibility_ms_ += elapsed;
	return elapsed;
}

void BubbleLODManager::ensure_far_instances(ArchetypeRuntime &r_archetype) {
	for (size_t i = 0; i < r_archetype.far_layers.size(); ++i) {
		ArchetypeRuntime::FarLayer &layer = r_archetype.far_layers[i];
		MultiMeshInstance3D *instance = far_layer_instance(layer);
		if (instance != nullptr && !instance->is_queued_for_deletion()) {
			continue;
		}
		if (layer.mesh.is_null()) {
			continue;
		}

		if (layer.multimesh.is_null()) {
			layer.multimesh.instantiate();
			layer.multimesh->set_transform_format(MultiMesh::TRANSFORM_3D);
			layer.multimesh->set_mesh(layer.mesh);
			layer.multimesh->set_instance_count(0);
		}

		instance = memnew(MultiMeshInstance3D);
		String name = String("FarVisual_") + String(r_archetype.name);
		if (i > 0) {
			name += String("_") + String::num_int64(static_cast<int64_t>(i + 1));
		}
		instance->set_name(name);
		instance->set_as_top_level(true);
		instance->set_multimesh(layer.multimesh);
		// The band is a moving background population: shadows and GI would
		// double the draw cost for no visual benefit at 150-450 m.
		instance->set_cast_shadows_setting(GeometryInstance3D::SHADOW_CASTING_SETTING_OFF);
		instance->set_gi_mode(GeometryInstance3D::GI_MODE_DISABLED);
		if (layer.material_override.is_valid()) {
			instance->set_material_override(layer.material_override);
		}
		if (layer.material_overlay.is_valid()) {
			instance->set_material_overlay(layer.material_overlay);
		}
		set_far_layer_visibility(instance, false, profiling_enabled_);
		layer.instance_id = ObjectID(instance->get_instance_id());
		add_child(instance);
	}
}

void BubbleLODManager::hide_far_visuals(bool p_profile) {
	if (moving_retirement_pending_) {
		const bool pruned = prune_moving_slots();
#ifdef DEBUG_ENABLED
		if (pruned) {
			DEV_ASSERT(validate_moving_slot_invariant());
		}
#endif
	}
	for (auto &entry : archetypes_) {
		ArchetypeRuntime &archetype = entry.second;
		archetype.far_indices.clear();
		archetype.dirty_far_indices.clear();
		for (auto &layer : archetype.far_layers) {
			layer.bounds = AABB();
			layer.has_bounds = false;
			layer.exact_bounds_diagonal = 0.0;
			layer.dirty_bounds_updates = 0;
			MultiMeshInstance3D *instance = far_layer_instance(layer);
			if (instance != nullptr) {
				set_far_layer_visibility(instance, false, p_profile);
			}
		}
	}
	far_dense_index_.assign(sim_.capacity(), -1);
	far_membership_valid_ = false;
	far_visuals_hidden_ = true;
	far_has_last_focus_ = false;
	far_full_rebuild_ = true;
}

void BubbleLODManager::hide_far_visuals_if_needed(bool p_profile) {
	// far_visuals_hidden_ is only a cache; real layer-node visibility is the
	// source of truth. If a layer was re-shown externally or by a lifecycle
	// hook while the flag said hidden, reconcile through hide_far_visuals()
	// instead of returning early and leaving stale geometry visible.
	bool stale_visible_layer = false;
	if (far_visuals_hidden_) {
		for (const auto &entry : archetypes_) {
			for (const auto &layer : entry.second.far_layers) {
				MultiMeshInstance3D *instance = far_layer_instance(layer);
				if (instance != nullptr && instance->is_visible()) {
					stale_visible_layer = true;
					break;
				}
			}
			if (stale_visible_layer) {
				break;
			}
		}
	}
	if (!far_visuals_hidden_ || stale_visible_layer) {
		hide_far_visuals(p_profile);
		return;
	}
	if (moving_retirement_pending_) {
		const bool pruned = prune_moving_slots();
#ifdef DEBUG_ENABLED
		if (pruned) {
			DEV_ASSERT(validate_moving_slot_invariant());
		}
#endif
	}
	far_has_last_focus_ = false;
	far_full_rebuild_ = true;
}

void BubbleLODManager::update_far_visuals(const Vector3 &p_focus) {
	const bool profiling = profiling_enabled_;
	if (far_visual_radius_ <= 0.0 || far_visual_radius_ <= activate_radius_) {
		hide_far_visuals_if_needed(profiling);
		far_full_rebuild_ = true;
		return;
	}

	if (!far_has_last_focus_ || far_last_focus_ != p_focus) {
		far_has_last_focus_ = true;
		far_last_focus_ = p_focus;
		invalidate_far_full();
	}
	if (!far_full_rebuild_ && !far_membership_valid_) {
		invalidate_far_full();
	}

	const double activate_sq = activate_radius_ * activate_radius_;
	const double far_sq = far_visual_radius_ * far_visual_radius_;
	const uint32_t capacity = sim_.capacity();
	const uint8_t *states = sim_.state_data();
	ensure_far_runtime_capacity();

	// Structural/layer validation for clean/incremental candidates. This is
	// O(archetypes + layers), never per entity, and preserves external layer
	// deletion recovery and visibility restoration on otherwise clean ticks.
	if (!far_full_rebuild_) {
		bool force_rebuild = false;
		for (auto &entry : archetypes_) {
			ArchetypeRuntime &archetype = entry.second;
			if (archetype.far_layers.empty()) {
				continue;
			}
			if (archetype.far_indices.empty()) {
				// Empty member sets hide their layers on full rebuild. Detect
				// external un-hiding on an otherwise clean tick so the layer is
				// hidden again, matching the previous per-tick visibility restore.
				for (auto &layer : archetype.far_layers) {
					MultiMeshInstance3D *instance = far_layer_instance(layer);
					if (instance != nullptr && !instance->is_queued_for_deletion() && instance->is_visible()) {
						force_rebuild = true;
						break;
					}
				}
				if (force_rebuild) {
					break;
				}
				continue;
			}
			const size_t count = archetype.far_indices.size();
			for (auto &layer : archetype.far_layers) {
				if (layer.multimesh.is_null() || !layer.has_bounds || layer.capacity < count) {
					force_rebuild = true;
					break;
				}
				MultiMeshInstance3D *instance = far_layer_instance(layer);
				if (instance == nullptr || instance->is_queued_for_deletion() || !instance->is_visible()) {
					force_rebuild = true;
					break;
				}
			}
			if (force_rebuild) {
				break;
			}
		}
		if (force_rebuild) {
			invalidate_far_full();
		}
	}

	if (!far_full_rebuild_) {
		// Membership-stable path: scan only the manager-maintained FROZEN moving
		// list (never full capacity), validate membership transitions and gather
		// transform-dirty far members.
		for (auto &entry : archetypes_) {
			entry.second.dirty_far_indices.clear();
		}
		StageClock::time_point scan_start = StageClock::time_point();
		if (profiling) {
			scan_start = StageClock::now();
		}
		bool membership_changed = false;
		size_t dirty_count = 0;
		size_t write_pos = 0;
		bool moving_list_compacted = false;
		const float *vel = sim_.velocity_data();
		const size_t moving_count_before = moving_slots_.size();
		for (size_t read = 0; read < moving_count_before; ++read) {
			const uint32_t index = moving_slots_[read];
			const bool frozen = index < capacity && states[index] == SimState::STATE_FROZEN;
			bool keep_for_future = false;
			if (frozen) {
				const size_t vb = static_cast<size_t>(index) * 3u;
				keep_for_future = vel[vb + 0] != 0.0f || vel[vb + 1] != 0.0f || vel[vb + 2] != 0.0f;
			}
			const int32_t old_index = (index < moving_slot_index_.size()) ? moving_slot_index_[index] : -1;
			if (!frozen) {
				// A non-frozen entry should have been retired by its state
				// transition and full invalidation. Drop it defensively and force
				// a full rebuild so no stale membership can survive.
				if (index < moving_slot_index_.size()) {
					moving_slot_index_[index] = -1;
				}
				if (old_index >= 0) {
					moving_list_compacted = true;
				}
				membership_changed = true;
				continue;
			}
			if (keep_for_future) {
				moving_slots_[write_pos] = index;
				if (write_pos != read || old_index != static_cast<int32_t>(write_pos)) {
					if (index < moving_slot_index_.size()) {
						moving_slot_index_[index] = static_cast<int32_t>(write_pos);
					}
					moving_list_compacted = true;
				}
				++write_pos;
			} else {
				// FROZEN with zero velocity: this slot was tracked for the
				// integration phase earlier in this tick. Consume it once as
				// transform-dirty below, then retire it from future moving scans.
				if (index < moving_slot_index_.size()) {
					moving_slot_index_[index] = -1;
				}
				moving_list_compacted = true;
			}
			if (membership_changed) {
				continue;
			}
			auto it = archetypes_.find(sim_.meta(index).archetype_id);
			if (it == archetypes_.end() || it->second.far_layers.empty()) {
				continue;
			}
			const bool in_band = far_band_contains(sim_.get_position(index), sim_.meta(index).rot_y, p_focus,
					activate_sq, far_sq);
			const int32_t dense = (index < far_dense_index_.size()) ? far_dense_index_[index] : -1;
			ArchetypeRuntime &archetype = it->second;
			if (dense < 0) {
				if (in_band) {
					membership_changed = true;
				}
				continue;
			}
			if (static_cast<size_t>(dense) >= archetype.far_indices.size() ||
					archetype.far_indices[static_cast<size_t>(dense)] != index) {
				membership_changed = true;
				continue;
			}
			if (!in_band) {
				membership_changed = true;
				continue;
			}
			archetype.dirty_far_indices.push_back(index);
			++dirty_count;
		}
		moving_slots_.resize(write_pos);
		moving_retirement_pending_ = false;
#ifdef DEBUG_ENABLED
		if (moving_list_compacted) {
			DEV_ASSERT(validate_moving_slot_invariant());
		}
#endif

		if (membership_changed) {
			invalidate_far_full();
			for (auto &entry : archetypes_) {
				entry.second.dirty_far_indices.clear();
			}
		} else {
			if (profiling) {
				prof_slots_scanned_ = 0;
				prof_frozen_slots_scanned_ = static_cast<int64_t>(write_pos);
				prof_far_collect_ms_ = stage_elapsed_ms(scan_start);
				int64_t total_members = 0;
				int64_t total_layers = 0;
				for (auto &entry : archetypes_) {
					total_members += static_cast<int64_t>(entry.second.far_indices.size());
					total_layers += static_cast<int64_t>(entry.second.far_layers.size());
				}
				prof_far_entities_ = total_members;
				prof_far_layers_total_ = total_layers;
			}
			if (dirty_count == 0) {
				// Clean fast path: no far-slot scan, transform, bounds, buffer,
				// upload, AABB or visibility work.
				if (profiling) {
					prof_dirty_entities_ = 0;
				}
				return;
			}

			// Incremental dirty update: membership is stable, so dense indices
			// stay valid. Root transforms are computed once per dirty entity and
			// reused across every layer of its archetype.
			// Preflight every dirty archetype/layer before mutating any buffer,
			// bounds or profile counter. A defensive mismatch invalidates far
			// state and falls through to the full rebuild below in this same
			// update call, without partial writes or duplicate uploads.
			bool incremental_invalidated = false;
			for (auto &entry : archetypes_) {
				ArchetypeRuntime &archetype = entry.second;
				if (archetype.dirty_far_indices.empty()) {
					continue;
				}
				const size_t dirty_n = archetype.dirty_far_indices.size();
				if (dirty_n == 0) {
					continue;
				}
				for (size_t k = 0; k < dirty_n; ++k) {
					const uint32_t index = archetype.dirty_far_indices[k];
					const int32_t dense = (index < far_dense_index_.size()) ? far_dense_index_[index] : -1;
					if (dense < 0 || static_cast<size_t>(dense) >= archetype.far_indices.size() ||
							archetype.far_indices[static_cast<size_t>(dense)] != index ||
							index >= capacity || states[index] != SimState::STATE_FROZEN ||
							sim_.meta(index).archetype_id != entry.first) {
						incremental_invalidated = true;
						break;
					}
				}
				if (incremental_invalidated) {
					break;
				}
				for (auto &layer : archetype.far_layers) {
					MultiMeshInstance3D *instance = far_layer_instance(layer);
					if (instance == nullptr || instance->is_queued_for_deletion() ||
							layer.multimesh.is_null() || !layer.has_bounds ||
							layer.capacity < archetype.far_indices.size() ||
							layer.buffer.size() < static_cast<int64_t>(layer.capacity) * 12) {
						incremental_invalidated = true;
						break;
					}
				}
				if (incremental_invalidated) {
					break;
				}
			}
			if (!incremental_invalidated) {
				for (auto &entry : archetypes_) {
					ArchetypeRuntime &archetype = entry.second;
					if (archetype.dirty_far_indices.empty()) {
						continue;
					}
					const size_t dirty_n = archetype.dirty_far_indices.size();

					far_dirty_root_basis_scratch_.resize(dirty_n);
					far_dirty_root_origin_scratch_.resize(dirty_n);
					StageClock::time_point root_start = StageClock::time_point();
					if (profiling) {
						root_start = StageClock::now();
					}
					for (size_t k = 0; k < dirty_n; ++k) {
						const uint32_t index = archetype.dirty_far_indices[k];
						const SimState::ColdMeta &meta = sim_.meta(index);
						const Vector3 root_origin = sim_.get_position(index);
						const Basis root_basis = archetype.baseline_transform.basis.rotated(
								Vector3::UP, static_cast<real_t>(meta.rot_y) - archetype.baseline_yaw);
						far_dirty_root_basis_scratch_[k] = root_basis;
						far_dirty_root_origin_scratch_[k] = root_origin;
					}
					if (profiling) {
						const double root_ms = stage_elapsed_ms(root_start);
						prof_far_transform_ms_ += root_ms;
						prof_far_transform_bounds_ms_ += root_ms;
					}

					for (auto &layer : archetype.far_layers) {
						float *data = layer.buffer.ptrw();
						const Vector3 local_center = layer.local_bounds.position + layer.local_bounds.size * 0.5f;
						const Vector3 local_half = layer.local_bounds.size * 0.5f;
						const AABB old_bounds = layer.bounds;

						if (profiling) {
							constexpr int32_t PROFILE_CHUNK = 256;
							Basis cached_basis[PROFILE_CHUNK];
							Vector3 cached_origin[PROFILE_CHUNK];
							for (int32_t chunk_start = 0; chunk_start < static_cast<int32_t>(dirty_n); chunk_start += PROFILE_CHUNK) {
								const int32_t chunk_count = std::min<int32_t>(PROFILE_CHUNK,
										static_cast<int32_t>(dirty_n) - chunk_start);
								const StageClock::time_point transform_start = StageClock::now();
								for (int32_t k = 0; k < chunk_count; ++k) {
									const size_t cache_index = static_cast<size_t>(chunk_start + k);
									const Basis &root_basis = far_dirty_root_basis_scratch_[cache_index];
									const Vector3 &root_origin = far_dirty_root_origin_scratch_[cache_index];
									cached_basis[k] = root_basis * layer.transform.basis;
									cached_origin[k] = root_origin + root_basis.xform(layer.transform.origin);
								}
								{
									const double transform_ms = stage_elapsed_ms(transform_start);
									prof_far_transform_ms_ += transform_ms;
									prof_far_transform_bounds_ms_ += transform_ms;
								}

								const StageClock::time_point populate_start = StageClock::now();
								for (int32_t k = 0; k < chunk_count; ++k) {
									const uint32_t index = archetype.dirty_far_indices[static_cast<size_t>(chunk_start + k)];
									const size_t base = static_cast<size_t>(far_dense_index_[index]) * 12u;
									const Basis &instance_basis = cached_basis[k];
									const Vector3 &instance_origin = cached_origin[k];
									data[base + 0] = instance_basis.rows[0][0];
									data[base + 1] = instance_basis.rows[0][1];
									data[base + 2] = instance_basis.rows[0][2];
									data[base + 3] = instance_origin.x;
									data[base + 4] = instance_basis.rows[1][0];
									data[base + 5] = instance_basis.rows[1][1];
									data[base + 6] = instance_basis.rows[1][2];
									data[base + 7] = instance_origin.y;
									data[base + 8] = instance_basis.rows[2][0];
									data[base + 9] = instance_basis.rows[2][1];
									data[base + 10] = instance_basis.rows[2][2];
									data[base + 11] = instance_origin.z;
								}
								{
									const double populate_ms = stage_elapsed_ms(populate_start);
									prof_far_buffer_populate_ms_ += populate_ms;
									prof_far_transform_bounds_ms_ += populate_ms;
								}

								const StageClock::time_point bounds_start = StageClock::now();
								for (int32_t k = 0; k < chunk_count; ++k) {
									const Basis &instance_basis = cached_basis[k];
									const Vector3 &instance_origin = cached_origin[k];
									const Vector3 world_center = instance_origin + instance_basis.xform(local_center);
									const Vector3 world_half(
											std::abs(instance_basis.rows[0][0]) * local_half.x +
													std::abs(instance_basis.rows[0][1]) * local_half.y +
													std::abs(instance_basis.rows[0][2]) * local_half.z,
											std::abs(instance_basis.rows[1][0]) * local_half.x +
													std::abs(instance_basis.rows[1][1]) * local_half.y +
													std::abs(instance_basis.rows[1][2]) * local_half.z,
											std::abs(instance_basis.rows[2][0]) * local_half.x +
													std::abs(instance_basis.rows[2][1]) * local_half.y +
													std::abs(instance_basis.rows[2][2]) * local_half.z);
									layer.bounds.expand_to(world_center - world_half);
									layer.bounds.expand_to(world_center + world_half);
								}
								{
									const double bounds_ms = stage_elapsed_ms(bounds_start);
									prof_far_bounds_ms_ += bounds_ms;
									prof_far_transform_bounds_ms_ += bounds_ms;
								}
							}
						} else {
							for (size_t k = 0; k < dirty_n; ++k) {
								const uint32_t index = archetype.dirty_far_indices[k];
								const Basis &root_basis = far_dirty_root_basis_scratch_[k];
								const Vector3 &root_origin = far_dirty_root_origin_scratch_[k];
								const Basis instance_basis = root_basis * layer.transform.basis;
								const Vector3 instance_origin = root_origin + root_basis.xform(layer.transform.origin);
								const size_t base = static_cast<size_t>(far_dense_index_[index]) * 12u;
								data[base + 0] = instance_basis.rows[0][0];
								data[base + 1] = instance_basis.rows[0][1];
								data[base + 2] = instance_basis.rows[0][2];
								data[base + 3] = instance_origin.x;
								data[base + 4] = instance_basis.rows[1][0];
								data[base + 5] = instance_basis.rows[1][1];
								data[base + 6] = instance_basis.rows[1][2];
								data[base + 7] = instance_origin.y;
								data[base + 8] = instance_basis.rows[2][0];
								data[base + 9] = instance_basis.rows[2][1];
								data[base + 10] = instance_basis.rows[2][2];
								data[base + 11] = instance_origin.z;
								const Vector3 world_center = instance_origin + instance_basis.xform(local_center);
								const Vector3 world_half(
										std::abs(instance_basis.rows[0][0]) * local_half.x +
												std::abs(instance_basis.rows[0][1]) * local_half.y +
												std::abs(instance_basis.rows[0][2]) * local_half.z,
										std::abs(instance_basis.rows[1][0]) * local_half.x +
												std::abs(instance_basis.rows[1][1]) * local_half.y +
												std::abs(instance_basis.rows[1][2]) * local_half.z,
										std::abs(instance_basis.rows[2][0]) * local_half.x +
												std::abs(instance_basis.rows[2][1]) * local_half.y +
												std::abs(instance_basis.rows[2][2]) * local_half.z);
								layer.bounds.expand_to(world_center - world_half);
								layer.bounds.expand_to(world_center + world_half);
							}
						}

						StageClock::time_point upload_start = StageClock::time_point();
						if (profiling) {
							upload_start = StageClock::now();
						}
						layer.multimesh->set_buffer(layer.buffer);
						if (profiling) {
							const double upload_ms = stage_elapsed_ms(upload_start);
							prof_far_buffer_upload_ms_ += upload_ms;
							prof_far_upload_ms_ += upload_ms;
							++prof_multi_mesh_uploads_;
							prof_buffer_upload_bytes_ +=
									static_cast<int64_t>(layer.buffer.size()) * static_cast<int64_t>(sizeof(float));
						}
						const bool bounds_changed =
								layer.bounds.position != old_bounds.position || layer.bounds.size != old_bounds.size;
						if (bounds_changed) {
							StageClock::time_point aabb_start = StageClock::time_point();
							if (profiling) {
								aabb_start = StageClock::now();
							}
							AABB upload_bounds = layer.bounds;
							upload_bounds.grow_by(0.01f);
							layer.multimesh->set_custom_aabb(upload_bounds);
							if (profiling) {
								const double aabb_ms = stage_elapsed_ms(aabb_start);
								prof_far_aabb_update_ms_ += aabb_ms;
								prof_far_upload_ms_ += aabb_ms;
								++prof_aabb_updates_;
							}
						}
						++layer.dirty_bounds_updates;
						const double layer_diagonal = layer.bounds.size.length();
						const double reference_diagonal = (layer.exact_bounds_diagonal > 1e-6)
								? layer.exact_bounds_diagonal
								: 1e-6;
						if (layer.dirty_bounds_updates >= FAR_BOUNDS_MAX_DIRTY_UPDATES ||
								layer_diagonal > reference_diagonal * FAR_BOUNDS_DIAGONAL_GROWTH_FACTOR) {
							// Bounded conservative bounds: exact recompute through the
							// full rebuild path on the next tick.
							far_full_rebuild_ = true;
						}
						if (profiling) {
							++prof_far_layers_;
							prof_transforms_written_ += static_cast<int64_t>(dirty_n);
							prof_buffer_capacity_ += static_cast<int64_t>(layer.capacity);
						}
					}
					archetype.dirty_far_indices.clear();
				}
				for (auto &entry : archetypes_) {
					entry.second.dirty_far_indices.clear();
				}
				far_visuals_hidden_ = false;
				if (profiling) {
					prof_dirty_entities_ = static_cast<int64_t>(dirty_count);
				}
				return;
			}
			invalidate_far_full();
			for (auto &entry : archetypes_) {
				entry.second.dirty_far_indices.clear();
			}
		}
	}

	// ---------------------------------------------------------------------
	// Full rebuild fallback: used on first update, focus/radius/structural
	// changes, membership transitions, external layer recovery, load/clear and
	// bounded-AABB exact refresh. Also rebuilds far_dense_index_ exactly.
	// ---------------------------------------------------------------------
	StageClock::time_point collect_start = StageClock::time_point();
	if (profiling) {
		collect_start = StageClock::now();
	}
	const bool moving_list_pruned = prune_moving_slots();
#ifdef DEBUG_ENABLED
	if (moving_list_pruned) {
		DEV_ASSERT(validate_moving_slot_invariant());
	}
#endif
	for (auto &entry : archetypes_) {
		entry.second.far_indices.clear();
		entry.second.dirty_far_indices.clear();
	}
	far_dense_index_.assign(capacity, -1);
	far_membership_valid_ = false;

	if (profiling) {
		prof_far_entities_ = 0;
		prof_far_layers_total_ = 0;
		prof_slots_scanned_ = static_cast<int64_t>(capacity);
		prof_frozen_slots_scanned_ = 0;
		for (auto &entry : archetypes_) {
			prof_far_layers_total_ += static_cast<int64_t>(entry.second.far_layers.size());
		}
		prof_far_reset_ms_ = stage_elapsed_ms(collect_start);

		if (prof_slot_archetypes_.size() < capacity) {
			prof_slot_archetypes_.resize(capacity, nullptr);
		}
		StageClock::time_point stage_start = StageClock::now();
		for (uint32_t i = 0; i < capacity; ++i) {
			if (states[i] != SimState::STATE_FROZEN) {
				continue;
			}
			++prof_frozen_slots_scanned_;
			auto it = archetypes_.find(sim_.meta(i).archetype_id);
			prof_slot_archetypes_[i] = (it == archetypes_.end() || it->second.far_layers.empty())
					? nullptr
					: &it->second;
		}
		prof_far_archetype_resolve_ms_ = stage_elapsed_ms(stage_start);

		stage_start = StageClock::now();
		for (uint32_t i = 0; i < capacity; ++i) {
			if (states[i] != SimState::STATE_FROZEN) {
				continue;
			}
			ArchetypeRuntime *resolved = prof_slot_archetypes_[i];
			if (resolved == nullptr) {
				continue;
			}
			if (!far_band_contains(sim_.get_position(i), sim_.meta(i).rot_y, p_focus,
					activate_sq, far_sq)) {
				continue;
			}
			far_dense_index_[i] = static_cast<int32_t>(resolved->far_indices.size());
			resolved->far_indices.push_back(i);
			++prof_far_entities_;
		}
		prof_far_slot_collect_ms_ = stage_elapsed_ms(stage_start);
		prof_dirty_entities_ = prof_far_entities_;
		prof_far_collect_ms_ = stage_elapsed_ms(collect_start);
	} else {
		for (uint32_t i = 0; i < capacity; ++i) {
			if (states[i] != SimState::STATE_FROZEN) {
				continue;
			}
			auto it = archetypes_.find(sim_.meta(i).archetype_id);
			if (it == archetypes_.end() || it->second.far_layers.empty()) {
				continue;
			}
			if (!far_band_contains(sim_.get_position(i), sim_.meta(i).rot_y, p_focus,
					activate_sq, far_sq)) {
				continue;
			}
			far_dense_index_[i] = static_cast<int32_t>(it->second.far_indices.size());
			it->second.far_indices.push_back(i);
		}
	}
	far_membership_valid_ = true;
	far_full_rebuild_ = false;
#ifdef DEBUG_ENABLED
	DEV_ASSERT(validate_far_membership_invariant(p_focus));
#endif

	bool any_visible_layer = false;
	for (auto &entry : archetypes_) {
		ArchetypeRuntime &archetype = entry.second;
		if (archetype.far_layers.empty()) {
			continue;
		}
		if (archetype.far_indices.empty()) {
			for (auto &layer : archetype.far_layers) {
				layer.bounds = AABB();
				layer.has_bounds = false;
				layer.exact_bounds_diagonal = 0.0;
				layer.dirty_bounds_updates = 0;
				MultiMeshInstance3D *instance = far_layer_instance(layer);
				if (instance != nullptr) {
					set_far_layer_visibility(instance, false, profiling);
				}
			}
			continue;
		}

		StageClock::time_point prepare_start = StageClock::time_point();
		if (profiling) {
			prepare_start = StageClock::now();
		}
		ensure_far_instances(archetype);
		if (profiling) {
			prof_far_layer_prepare_ms_ += stage_elapsed_ms(prepare_start);
		}
		const int32_t count = static_cast<int32_t>(archetype.far_indices.size());

		for (auto &layer : archetype.far_layers) {
			StageClock::time_point lookup_start = StageClock::time_point();
			if (profiling) {
				lookup_start = StageClock::now();
			}
			MultiMeshInstance3D *instance = far_layer_instance(layer);
			if (profiling) {
				prof_far_layer_prepare_ms_ += stage_elapsed_ms(lookup_start);
			}
			if (instance == nullptr || layer.multimesh.is_null()) {
				continue;
			}

			uint32_t layer_capacity = layer.capacity;
			if (layer_capacity < static_cast<uint32_t>(count)) {
				StageClock::time_point grow_start = StageClock::time_point();
				if (profiling) {
					grow_start = StageClock::now();
				}
				uint32_t new_capacity = (layer_capacity == 0) ? 1u : layer_capacity;
				while (new_capacity < static_cast<uint32_t>(count)) {
					new_capacity *= 2u;
				}
				if (layer.buffer.resize(static_cast<int64_t>(new_capacity) * 12) != OK) {
					if (profiling) {
						const double grow_ms = stage_elapsed_ms(grow_start);
						prof_far_buffer_grow_ms_ += grow_ms;
						prof_far_upload_ms_ += grow_ms;
					}
					ERR_PRINT("bubble_lod: failed to resize a far-visual buffer.");
					layer.has_bounds = false;
					set_far_layer_visibility(instance, false, profiling);
					continue;
				}
				layer.multimesh->set_instance_count(static_cast<int32_t>(new_capacity));
				layer.capacity = new_capacity;
				if (profiling) {
					const double grow_ms = stage_elapsed_ms(grow_start);
					prof_far_buffer_grow_ms_ += grow_ms;
					prof_far_upload_ms_ += grow_ms;
					++prof_buffer_reallocations_;
				}
			}
			if (profiling) {
				const StageClock::time_point vis_start = StageClock::now();
				layer.multimesh->set_visible_instance_count(count);
				const double vis_count_ms = stage_elapsed_ms(vis_start);
				prof_far_visible_count_ms_ += vis_count_ms;
				prof_far_upload_ms_ += vis_count_ms;
			} else {
				layer.multimesh->set_visible_instance_count(count);
			}

			float *data = layer.buffer.ptrw();
			const Vector3 local_center = layer.local_bounds.position + layer.local_bounds.size * 0.5f;
			const Vector3 local_half = layer.local_bounds.size * 0.5f;
			AABB bounds;
			bool have_bounds = false;
			if (profiling) {
				constexpr int32_t PROFILE_CHUNK = 256;
				Basis cached_basis[PROFILE_CHUNK];
				Vector3 cached_origin[PROFILE_CHUNK];
				for (int32_t chunk_start = 0; chunk_start < count; chunk_start += PROFILE_CHUNK) {
					const int32_t chunk_count = std::min<int32_t>(PROFILE_CHUNK, count - chunk_start);
					const StageClock::time_point transform_start = StageClock::now();
					for (int32_t k = 0; k < chunk_count; ++k) {
						const uint32_t index = archetype.far_indices[static_cast<size_t>(chunk_start + k)];
						const SimState::ColdMeta &meta = sim_.meta(index);
						const Vector3 root_origin = sim_.get_position(index);
						const Basis root_basis = archetype.baseline_transform.basis.rotated(
								Vector3::UP, static_cast<real_t>(meta.rot_y) - archetype.baseline_yaw);
						cached_basis[k] = root_basis * layer.transform.basis;
						cached_origin[k] = root_origin + root_basis.xform(layer.transform.origin);
					}
					{
						const double transform_ms = stage_elapsed_ms(transform_start);
						prof_far_transform_ms_ += transform_ms;
						prof_far_transform_bounds_ms_ += transform_ms;
					}

					const StageClock::time_point populate_start = StageClock::now();
					for (int32_t k = 0; k < chunk_count; ++k) {
						const int32_t j = chunk_start + k;
						const Basis &instance_basis = cached_basis[k];
						const Vector3 &instance_origin = cached_origin[k];
						const size_t base = static_cast<size_t>(j) * 12u;
						data[base + 0] = instance_basis.rows[0][0];
						data[base + 1] = instance_basis.rows[0][1];
						data[base + 2] = instance_basis.rows[0][2];
						data[base + 3] = instance_origin.x;
						data[base + 4] = instance_basis.rows[1][0];
						data[base + 5] = instance_basis.rows[1][1];
						data[base + 6] = instance_basis.rows[1][2];
						data[base + 7] = instance_origin.y;
						data[base + 8] = instance_basis.rows[2][0];
						data[base + 9] = instance_basis.rows[2][1];
						data[base + 10] = instance_basis.rows[2][2];
						data[base + 11] = instance_origin.z;
					}
					{
						const double populate_ms = stage_elapsed_ms(populate_start);
						prof_far_buffer_populate_ms_ += populate_ms;
						prof_far_transform_bounds_ms_ += populate_ms;
					}

					const StageClock::time_point bounds_start = StageClock::now();
					for (int32_t k = 0; k < chunk_count; ++k) {
						const Basis &instance_basis = cached_basis[k];
						const Vector3 &instance_origin = cached_origin[k];
						const Vector3 world_center = instance_origin + instance_basis.xform(local_center);
						const Vector3 world_half(
								std::abs(instance_basis.rows[0][0]) * local_half.x +
										std::abs(instance_basis.rows[0][1]) * local_half.y +
										std::abs(instance_basis.rows[0][2]) * local_half.z,
								std::abs(instance_basis.rows[1][0]) * local_half.x +
										std::abs(instance_basis.rows[1][1]) * local_half.y +
										std::abs(instance_basis.rows[1][2]) * local_half.z,
								std::abs(instance_basis.rows[2][0]) * local_half.x +
										std::abs(instance_basis.rows[2][1]) * local_half.y +
										std::abs(instance_basis.rows[2][2]) * local_half.z);
						const Vector3 bounds_min = world_center - world_half;
						const Vector3 bounds_max = world_center + world_half;
						if (!have_bounds) {
							bounds = AABB(bounds_min, bounds_max - bounds_min);
							have_bounds = true;
						} else {
							bounds.expand_to(bounds_min);
							bounds.expand_to(bounds_max);
						}
					}
					{
						const double bounds_ms = stage_elapsed_ms(bounds_start);
						prof_far_bounds_ms_ += bounds_ms;
						prof_far_transform_bounds_ms_ += bounds_ms;
					}
				}
			} else {
				for (int32_t j = 0; j < count; ++j) {
					const uint32_t index = archetype.far_indices[static_cast<size_t>(j)];
					const SimState::ColdMeta &meta = sim_.meta(index);
					const Vector3 root_origin = sim_.get_position(index);
					const Basis root_basis = archetype.baseline_transform.basis.rotated(
							Vector3::UP, static_cast<real_t>(meta.rot_y) - archetype.baseline_yaw);
					const Basis instance_basis = root_basis * layer.transform.basis;
					const Vector3 instance_origin = root_origin + root_basis.xform(layer.transform.origin);
					const size_t base = static_cast<size_t>(j) * 12u;
					data[base + 0] = instance_basis.rows[0][0];
					data[base + 1] = instance_basis.rows[0][1];
					data[base + 2] = instance_basis.rows[0][2];
					data[base + 3] = instance_origin.x;
					data[base + 4] = instance_basis.rows[1][0];
					data[base + 5] = instance_basis.rows[1][1];
					data[base + 6] = instance_basis.rows[1][2];
					data[base + 7] = instance_origin.y;
					data[base + 8] = instance_basis.rows[2][0];
					data[base + 9] = instance_basis.rows[2][1];
					data[base + 10] = instance_basis.rows[2][2];
					data[base + 11] = instance_origin.z;

					const Vector3 world_center = instance_origin + instance_basis.xform(local_center);
					const Vector3 world_half(
							std::abs(instance_basis.rows[0][0]) * local_half.x +
									std::abs(instance_basis.rows[0][1]) * local_half.y +
									std::abs(instance_basis.rows[0][2]) * local_half.z,
							std::abs(instance_basis.rows[1][0]) * local_half.x +
									std::abs(instance_basis.rows[1][1]) * local_half.y +
									std::abs(instance_basis.rows[1][2]) * local_half.z,
							std::abs(instance_basis.rows[2][0]) * local_half.x +
									std::abs(instance_basis.rows[2][1]) * local_half.y +
									std::abs(instance_basis.rows[2][2]) * local_half.z);
					const Vector3 bounds_min = world_center - world_half;
					const Vector3 bounds_max = world_center + world_half;
					if (!have_bounds) {
						bounds = AABB(bounds_min, bounds_max - bounds_min);
						have_bounds = true;
					} else {
						bounds.expand_to(bounds_min);
						bounds.expand_to(bounds_max);
					}
				}
			}

			StageClock::time_point upload_start = StageClock::time_point();
			if (profiling) {
				upload_start = StageClock::now();
			}
			layer.multimesh->set_buffer(layer.buffer);
			if (profiling) {
				const double upload_ms = stage_elapsed_ms(upload_start);
				prof_far_buffer_upload_ms_ += upload_ms;
				prof_far_upload_ms_ += upload_ms;
				++prof_multi_mesh_uploads_;
				prof_buffer_upload_bytes_ +=
						static_cast<int64_t>(layer.buffer.size()) * static_cast<int64_t>(sizeof(float));
			}
			if (have_bounds) {
				layer.bounds = bounds;
				layer.has_bounds = true;
				layer.exact_bounds_diagonal = bounds.size.length();
				layer.dirty_bounds_updates = 0;
				StageClock::time_point aabb_start = StageClock::time_point();
				if (profiling) {
					aabb_start = StageClock::now();
				}
				AABB upload_bounds = bounds;
				upload_bounds.grow_by(0.01f);
				layer.multimesh->set_custom_aabb(upload_bounds);
				if (profiling) {
					const double aabb_ms = stage_elapsed_ms(aabb_start);
					prof_far_aabb_update_ms_ += aabb_ms;
					prof_far_upload_ms_ += aabb_ms;
					++prof_aabb_updates_;
				}
			} else {
				layer.has_bounds = false;
				layer.exact_bounds_diagonal = 0.0;
				layer.dirty_bounds_updates = 0;
			}
			const double visibility_ms = set_far_layer_visibility(instance, true, profiling);
			if (profiling) {
				prof_far_upload_ms_ += visibility_ms;
				++prof_far_layers_;
				prof_transforms_written_ += count;
				prof_buffer_capacity_ += static_cast<int64_t>(layer.capacity);
			}
			any_visible_layer = true;
		}
	}
	far_visuals_hidden_ = !any_visible_layer;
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

void BubbleLODManager::reset_parked_transform(Node3D *p_node, const ArchetypeRuntime &p_archetype) {
	if (p_node == nullptr) {
		return;
	}
	p_node->set_as_top_level(false);
	p_node->set_transform(p_archetype.baseline_transform);
}

void BubbleLODManager::set_payload_internal(uint32_t p_index, const Variant &p_payload) {
	if (p_payload.get_type() == Variant::NIL) {
		entity_payloads_.erase(p_index);
	} else {
		entity_payloads_[p_index] = p_payload;
	}
}

void BubbleLODManager::clear_payload_internal(uint32_t p_index) {
	entity_payloads_.erase(p_index);
}

void BubbleLODManager::capture_entity_payload(uint32_t p_index, Object *p_node) {
	if (p_node == nullptr) {
		return;
	}
	const StringName method("_bubble_lod_capture_state");
	if (!p_node->has_method(method)) {
		return;
	}
	hook_call_active_ = true;
	const Variant payload = p_node->call(method, sim_.handle_for(p_index));
	hook_call_active_ = false;
	if (payload.get_type() != Variant::NIL && !is_data_only_payload(payload)) {
		ERR_PRINT("bubble_lod: _bubble_lod_capture_state() returned a non-data payload "
				"(Object/Callable/Signal/RID or cyclic container); clearing stored payload.");
		clear_payload_internal(p_index);
		return;
	}
	set_payload_internal(p_index, payload);
}

void BubbleLODManager::reset_entity_hook(Object *p_node) {
	if (p_node == nullptr) {
		return;
	}
	const StringName method("_bubble_lod_reset_state");
	if (p_node->has_method(method)) {
		hook_call_active_ = true;
		p_node->call(method);
		hook_call_active_ = false;
	}
}

void BubbleLODManager::restore_entity_payload(uint32_t p_index, Object *p_node) {
	if (p_node == nullptr) {
		return;
	}
	const StringName method("_bubble_lod_restore_state");
	if (!p_node->has_method(method)) {
		return;
	}
	const auto it = entity_payloads_.find(p_index);
	const Variant payload = (it == entity_payloads_.end()) ? Variant() : it->second;
	hook_call_active_ = true;
	p_node->call(method, payload, sim_.handle_for(p_index));
	hook_call_active_ = false;
}

void BubbleLODManager::release_node(uint32_t p_index, Node3D *p_node, bool p_capture_payload) {
	if (p_node == nullptr) {
		return;
	}

	// Read the archetype before the slot is reused; this is what makes the
	// node available for the next activation of the same archetype.
	const uint32_t archetype_id = sim_.meta(p_index).archetype_id;
	if (p_capture_payload) {
		// The entity still owns p_node here: export script-owned state before
		// the node is reset and returned to the pool.
		capture_entity_payload(p_index, p_node);
	}
	// Gameplay reset hook runs on every return to the pool (even despawn), so
	// the next entity never inherits animation/physics/script state.
	reset_entity_hook(p_node);
	park_node(p_node);

	auto it = archetypes_.find(archetype_id);
	if (it != archetypes_.end()) {
		reset_parked_transform(p_node, it->second);
		it->second.pool.push_back(ObjectID(p_node->get_instance_id()));
	} else {
		p_node->set_as_top_level(false);
	}
}

real_t BubbleLODManager::active_slot_yaw(uint32_t p_index, const Node3D *p_node) const {
	const Basis current = p_node->get_global_transform().basis;
	const auto archetype_it = archetypes_.find(sim_.meta(p_index).archetype_id);
	if (archetype_it != archetypes_.end()) {
		const ArchetypeRuntime &archetype = archetype_it->second;
		const real_t slot_yaw = static_cast<real_t>(sim_.meta(p_index).rot_y);
		const Basis applied = archetype.baseline_transform.basis.rotated(
				Vector3::UP, slot_yaw - archetype.baseline_yaw);
		constexpr real_t BASIS_EPSILON = 0.0001f;
		bool unchanged = true;
		for (int row = 0; row < 3; ++row) {
			if (current.rows[row].distance_to(applied.rows[row]) > BASIS_EPSILON) {
				unchanged = false;
				break;
			}
		}
		if (unchanged) {
			// Untouched root basis: keep the slot yaw. Reading Euler y from
			// the orthonormalized transform would distort it when the
			// archetype baseline has non-uniform scale and pitch/roll.
			return slot_yaw;
		}
	}
	// Gameplay changed the root basis; take the global yaw from the node's
	// orthonormalized rotation so authored pitch/roll/scale do not leak in.
	return p_node->get_global_rotation().y;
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
	clear_moving_slot(p_index);
	invalidate_far_full();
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

	const auto arch_it = archetypes_.find(sim_.meta(p_index).archetype_id);
	const ArchetypeRuntime *archetype = (arch_it == archetypes_.end()) ? nullptr : &arch_it->second;
	p_node->set_process_mode(static_cast<Node::ProcessMode>(
			archetype != nullptr ? archetype->baseline_process_mode : PROCESS_MODE_INHERIT));
	p_node->set_visible(archetype != nullptr ? archetype->baseline_visible : true);
	// The manager is a plain Node, so a Node3D parented under it would inherit
	// an identity transform and could also be nested under a transformed
	// Node3D (e.g. a scene root). Top-level makes the node's transform truly
	// world-space, so set_global_transform() is exact regardless of where the
	// manager lives in the scene tree.
	p_node->set_as_top_level(true);

	// BubbleLOD owns slot position and yaw. Pitch/roll/scale reset to the
	// archetype's authored root basis every activation; entity-specific
	// pitch/roll/scale or gameplay state must be restored by the script hook.
	Basis target_basis;
	real_t baseline_yaw = 0.0;
	if (archetype != nullptr) {
		target_basis = archetype->baseline_transform.basis;
		baseline_yaw = archetype->baseline_yaw;
	}
	const real_t yaw_delta = static_cast<real_t>(sim_.meta(p_index).rot_y) - baseline_yaw;
	p_node->set_global_transform(
			Transform3D(target_basis.rotated(Vector3::UP, yaw_delta), sim_.get_position(p_index)));

	sim_.meta(p_index).node_oid = ObjectID(p_node->get_instance_id());
	active_by_index_[p_index] = p_node;
	sim_.set_state(p_index, SimState::STATE_ACTIVE);
	clear_moving_slot(p_index);
	invalidate_far_full();
	connect_watchdog(p_index, p_node);

	// Let the archetype restore entity-owned state before listeners observe
	// the activation. The node is already active and positioned here.
	restore_entity_payload(p_index, p_node);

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
			const Vector3 focus = node3d->get_global_position();
			if (!is_finite_vector(focus)) {
				return false;
			}
			r_focus = focus;
			return true;
		}
	}
	if (has_debug_focus_) {
		if (!is_finite_vector(debug_focus_)) {
			return false;
		}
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
	integration_completed_ = false;

	const StageClock::time_point tick_start = StageClock::now();
	const bool profiling = profiling_enabled_;
	if (profiling) {
		reset_stage_profile();
	}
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
	StageClock::time_point stage_start = tick_start;
	if (profiling) {
		stage_start = StageClock::now();
	}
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
	if (profiling) {
		prof_integration_ms_ = stage_elapsed_ms(stage_start);
	}
	integration_completed_ = true;

	if (focus_lost_now) {
		integration_completed_ = false;
		if (profiling) {
			stage_start = StageClock::now();
		}
		freeze_all_active();
		if (profiling) {
			prof_deactivation_ms_ += stage_elapsed_ms(stage_start);
		}
		hide_far_visuals_if_needed(profiling);
		emit_signal("focus_lost");
		const StageClock::time_point tick_end = StageClock::now();
		sim_ms_last_tick_ = std::chrono::duration<float, std::milli>(tick_end - tick_start).count();
		if (profiling) {
			prof_total_ms_ = sim_ms_last_tick_;
		}
		ticking_ = false;
		return;
	}

	// 2. Resolve the focus. Without one, transitions are skipped but far-field
	// kinematics still advance.
	Vector3 focus;
	if (!resolve_focus(focus)) {
		integration_completed_ = false;
		hide_far_visuals_if_needed(profiling);
		const StageClock::time_point tick_end = StageClock::now();
		sim_ms_last_tick_ = std::chrono::duration<float, std::milli>(tick_end - tick_start).count();
		if (profiling) {
			prof_total_ms_ = sim_ms_last_tick_;
		}
		ticking_ = false;
		return;
	}

	// 3. Deactivate pass: ACTIVE -> FROZEN when beyond the deactivate radius.
	if (profiling) {
		stage_start = StageClock::now();
	}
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
		// A non-finite active position is not a valid far/active candidate:
		// deactivate it so it cannot stay permanently active or poison far
		// transforms; finite distances within the hysteresis radius stay active.
		if (std::isfinite(dist_sq) && dist_sq <= deactivate_sq) {
			continue;
		}

		// Read back the live node state before parking it.
		sim_.set_position(index, node->get_global_position());
		sim_.meta(index).rot_y = static_cast<float>(active_slot_yaw(index, node));

		disconnect_watchdog(index, node);
		release_node(index, node, true);

		sim_.set_state(index, SimState::STATE_FROZEN);
		active_by_index_.erase(index);
		refresh_slot_moving(index);
		invalidate_far_full();

		emit_signal("entity_deactivated",
				static_cast<int64_t>(index),
				static_cast<int64_t>(sim_.generation_for(index)));
		++deactivations_last_tick_;
	}
	if (profiling) {
		prof_deactivation_ms_ = stage_elapsed_ms(stage_start);
		stage_start = StageClock::now();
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
		// Invalid positions are never activated (and therefore never enter the
		// far band either); NaN must not fall through the distance comparison.
		if (!std::isfinite(dist_sq) || dist_sq > activate_sq) {
			continue;
		}
		ActivationCandidate candidate;
		candidate.index = i;
		candidate.spawn_serial = sim_.spawn_serial_for(i);
		candidate.distance_sq = static_cast<float>(dist_sq);
		activation_scratch_.push_back(candidate);
	}
	if (profiling) {
		prof_activation_scan_ms_ = stage_elapsed_ms(stage_start);
		stage_start = StageClock::now();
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
	if (profiling) {
		prof_activation_sort_ms_ = stage_elapsed_ms(stage_start);
	}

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
		StageClock::time_point activation_start;
		if (profiling) {
			activation_start = StageClock::now();
		}
		Node3D *node = acquire_node(archetype_id, exhausted);
		if (profiling) {
			const StageClock::time_point now = StageClock::now();
			prof_node_acquire_ms_ += std::chrono::duration<double, std::milli>(now - activation_start).count();
			activation_start = now;
		}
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
		if (profiling) {
			prof_activation_ms_ += stage_elapsed_ms(activation_start);
		}
		++activated;
	}

	update_far_visuals(focus);
	integration_completed_ = false;

	const StageClock::time_point tick_end = StageClock::now();
	sim_ms_last_tick_ = std::chrono::duration<float, std::milli>(tick_end - tick_start).count();
	if (profiling) {
		prof_total_ms_ = sim_ms_last_tick_;
	}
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
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: spawn() cannot be called from a state hook.");
		return 0;
	}
	const int archetype_id = sim_.find_archetype_id(p_archetype);
	if (archetype_id < 0) {
		ERR_PRINT("bubble_lod: spawn() called with an unregistered archetype.");
		return 0;
	}
	const int64_t handle = sim_.spawn(static_cast<uint32_t>(archetype_id), p_position, Vector3(),
			static_cast<float>(p_rotation_y));
	const uint32_t index = static_cast<uint32_t>(static_cast<uint64_t>(handle) & 0xFFFFFFFFull);
	clear_payload_internal(index);
	// Explicit position/yaw/state creation: a new or recycled slot can enter
	// the far band, so invalidate membership and clear stale runtime tracking.
	ensure_far_runtime_capacity();
	clear_moving_slot(index);
	far_dense_index_[index] = -1;
	invalidate_far_full();
	return handle;
}

bool BubbleLODManager::despawn(int64_t p_handle) {
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: despawn() cannot be called from a state hook.");
		return false;
	}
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
			release_node(i, node, false);
		} else {
			watchdog_by_index_.erase(i);
		}
		active_by_index_.erase(i);
	} else {
		watchdog_by_index_.erase(i);
		active_by_index_.erase(i);
	}

	clear_payload_internal(i);
	const bool removed = sim_.despawn_by_index(i);
	clear_moving_slot(i);
	if (i < far_dense_index_.size()) {
		far_dense_index_[i] = -1;
	}
	invalidate_far_full();
	return removed;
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
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: set_entity_velocity() cannot be called from a state hook.");
		return false;
	}
	const int index = sim_.validate_handle(p_handle);
	if (index < 0) {
		return false;
	}
	// While a node is ACTIVE its transform is authoritative and this velocity
	// is not integrated; it takes effect when the entity freezes again.
	sim_.set_velocity(static_cast<uint32_t>(index), p_velocity);
	refresh_slot_moving(static_cast<uint32_t>(index));
	return true;
}

bool BubbleLODManager::set_entity_payload(int64_t p_handle, const Variant &p_payload) {
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: set_entity_payload() cannot be called from a state hook.");
		return false;
	}
	const int index = sim_.validate_handle(p_handle);
	if (index < 0) {
		return false;
	}
	if (p_payload.get_type() != Variant::NIL && !is_data_only_payload(p_payload)) {
		ERR_PRINT("bubble_lod: set_entity_payload() requires a data-only Variant payload "
				"(no Object, Callable, Signal, RID, or cyclic container).");
		return false;
	}
	set_payload_internal(static_cast<uint32_t>(index), p_payload);
	return true;
}

Variant BubbleLODManager::get_entity_payload(int64_t p_handle) const {
	const int index = sim_.validate_handle(p_handle);
	if (index < 0) {
		return Variant();
	}
	const auto it = entity_payloads_.find(static_cast<uint32_t>(index));
	if (it == entity_payloads_.end()) {
		return Variant();
	}
	return it->second;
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
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: debug_force_tick() cannot be called from a state hook.");
		return;
	}
	run_tick(static_cast<float>(p_delta));
}

void BubbleLODManager::reset_stage_profile() {
	prof_total_ms_ = 0.0;
	prof_integration_ms_ = 0.0;
	prof_activation_scan_ms_ = 0.0;
	prof_activation_sort_ms_ = 0.0;
	prof_node_acquire_ms_ = 0.0;
	prof_activation_ms_ = 0.0;
	prof_deactivation_ms_ = 0.0;
	prof_far_collect_ms_ = 0.0;
	prof_far_transform_bounds_ms_ = 0.0;
	prof_far_upload_ms_ = 0.0;
	prof_far_layers_ = 0;
	prof_far_entities_ = 0;
	prof_far_reset_ms_ = 0.0;
	prof_far_archetype_resolve_ms_ = 0.0;
	prof_far_slot_collect_ms_ = 0.0;
	prof_far_layer_prepare_ms_ = 0.0;
	prof_far_transform_ms_ = 0.0;
	prof_far_buffer_populate_ms_ = 0.0;
	prof_far_bounds_ms_ = 0.0;
	prof_far_buffer_grow_ms_ = 0.0;
	prof_far_visible_count_ms_ = 0.0;
	prof_far_buffer_upload_ms_ = 0.0;
	prof_far_aabb_update_ms_ = 0.0;
	prof_far_visibility_ms_ = 0.0;
	prof_slots_scanned_ = 0;
	prof_frozen_slots_scanned_ = 0;
	prof_dirty_entities_ = 0;
	prof_far_layers_total_ = 0;
	prof_transforms_written_ = 0;
	prof_multi_mesh_uploads_ = 0;
	prof_aabb_updates_ = 0;
	prof_buffer_reallocations_ = 0;
	prof_buffer_capacity_ = 0;
	prof_buffer_upload_bytes_ = 0;
	prof_visibility_writes_ = 0;
	prof_visibility_changes_ = 0;
}

void BubbleLODManager::set_profiling_enabled(bool p_enabled) {
	profiling_enabled_ = p_enabled;
	reset_stage_profile();
}

Dictionary BubbleLODManager::get_stage_profile() const {
	Dictionary result;
	result["enabled"] = profiling_enabled_;
	result["total_ms"] = prof_total_ms_;
	result["integration_ms"] = prof_integration_ms_;
	result["activation_scan_ms"] = prof_activation_scan_ms_;
	result["activation_sort_ms"] = prof_activation_sort_ms_;
	result["node_acquire_ms"] = prof_node_acquire_ms_;
	result["activation_ms"] = prof_activation_ms_;
	result["deactivation_ms"] = prof_deactivation_ms_;
	result["far_collect_ms"] = prof_far_collect_ms_;
	result["far_transform_bounds_ms"] = prof_far_transform_bounds_ms_;
	result["far_upload_ms"] = prof_far_upload_ms_;
	result["far_layers"] = prof_far_layers_;
	result["far_entities"] = prof_far_entities_;
	result["far_reset_ms"] = prof_far_reset_ms_;
	result["far_archetype_resolve_ms"] = prof_far_archetype_resolve_ms_;
	result["far_slot_collect_ms"] = prof_far_slot_collect_ms_;
	result["far_layer_prepare_ms"] = prof_far_layer_prepare_ms_;
	result["far_transform_ms"] = prof_far_transform_ms_;
	result["far_buffer_populate_ms"] = prof_far_buffer_populate_ms_;
	result["far_bounds_ms"] = prof_far_bounds_ms_;
	result["far_buffer_grow_ms"] = prof_far_buffer_grow_ms_;
	result["far_visible_count_ms"] = prof_far_visible_count_ms_;
	result["far_buffer_upload_ms"] = prof_far_buffer_upload_ms_;
	result["far_aabb_update_ms"] = prof_far_aabb_update_ms_;
	result["far_visibility_ms"] = prof_far_visibility_ms_;
	result["slots_scanned"] = prof_slots_scanned_;
	result["frozen_slots_scanned"] = prof_frozen_slots_scanned_;
	result["dirty_entities"] = prof_dirty_entities_;
	result["far_layers_total"] = prof_far_layers_total_;
	result["transforms_written"] = prof_transforms_written_;
	result["multi_mesh_uploads"] = prof_multi_mesh_uploads_;
	result["aabb_updates"] = prof_aabb_updates_;
	result["buffer_reallocations"] = prof_buffer_reallocations_;
	result["buffer_capacity"] = prof_buffer_capacity_;
	result["buffer_upload_bytes"] = prof_buffer_upload_bytes_;
	result["visibility_writes"] = prof_visibility_writes_;
	result["visibility_changes"] = prof_visibility_changes_;
	return result;
}

Error BubbleLODManager::save_world(const String &p_path) {
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: save_world() cannot be called from a state hook.");
		return ERR_BUSY;
	}
	if (p_path.is_empty()) {
		return ERR_INVALID_PARAMETER;
	}

	// Active node transforms and script payloads are authoritative; capture
	// them before the snapshot so a save taken mid-bubble preserves both.
	sync_active_for_save();
	std::vector<uint32_t> payload_indices;
	payload_indices.reserve(entity_payloads_.size());
	for (const auto &entry : entity_payloads_) {
		const uint32_t index = entry.first;
		if (index >= sim_.capacity() || sim_.state(index) == SimState::STATE_FREE ||
				entry.second.get_type() == Variant::NIL) {
			continue;
		}
		payload_indices.push_back(index);
	}
	std::sort(payload_indices.begin(), payload_indices.end());
	std::vector<SimState::PayloadRecord> payload_records;
	payload_records.reserve(payload_indices.size());
	for (uint32_t index : payload_indices) {
		const auto it = entity_payloads_.find(index);
		// All write paths validate data-only payloads; keep this guard so a
		// future path cannot emit a snapshot that load_world() rejects.
		if (!is_data_only_payload(it->second)) {
			continue;
		}
		PackedByteArray encoded = UtilityFunctions::var_to_bytes(it->second);
		if (encoded.is_empty()) {
			return ERR_OUT_OF_MEMORY;
		}
		SimState::PayloadRecord record;
		record.index = index;
		record.bytes = std::move(encoded);
		payload_records.push_back(std::move(record));
	}
	const PackedByteArray blob = sim_.serialize(true, payload_records);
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
	if (hook_call_active_) {
		ERR_PRINT("bubble_lod: load_world() cannot be called from a state hook.");
		return ERR_BUSY;
	}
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
	std::vector<SimState::PayloadRecord> loaded_records;
	const Error parse_error = loaded.deserialize(bytes, &loaded_records);
	if (parse_error != OK) {
		ERR_PRINT("bubble_lod: load_world() rejected the snapshot.");
		return parse_error;
	}

	// Decode payload blobs before committing so a bad payload cannot leave a
	// half-loaded world. Only non-NIL data-only Variants are valid payloads;
	// save_world() never emits anything else, so a NIL record, a non-data
	// value (including an EncodedObjectAsID placeholder), or an over-deep /
	// cyclic container marks the snapshot corrupt.
	std::unordered_map<uint32_t, Variant> loaded_payloads;
	loaded_payloads.reserve(loaded_records.size());
	for (const SimState::PayloadRecord &record : loaded_records) {
		Variant payload = UtilityFunctions::bytes_to_var(record.bytes);
		if (payload.get_type() == Variant::NIL || !is_data_only_payload(payload)) {
			ERR_PRINT("bubble_lod: load_world() rejected a snapshot with an invalid entity payload.");
			return ERR_FILE_CORRUPT;
		}
		loaded_payloads[record.index] = payload;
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
	entity_payloads_ = std::move(loaded_payloads);
	// Loaded snapshots replace every slot/state/position/yaw/velocity plane.
	// Reset runtime-only tracking and rebuild the moving-slot set from the
	// loaded data; the next tick does a full far membership/bounds rebuild.
	reset_far_runtime_tracking();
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
		capture_entity_payload(index, node);
		sim_.set_position(index, node->get_global_position());
		sim_.meta(index).rot_y = static_cast<float>(active_slot_yaw(index, node));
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
		sim_.meta(index).rot_y = static_cast<float>(active_slot_yaw(index, node));
		disconnect_watchdog(index, node);
		release_node(index, node, true);
		sim_.set_state(index, SimState::STATE_FROZEN);
		active_by_index_.erase(index);
		refresh_slot_moving(index);
		invalidate_far_full();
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
			release_node(index, node, false);
		}
	}
	active_by_index_.clear();
	watchdog_by_index_.clear();
	entity_payloads_.clear();
	sim_.reset();
	reset_far_runtime_tracking();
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
