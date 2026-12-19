#ifndef BUBBLE_LOD_MANAGER_H
#define BUBBLE_LOD_MANAGER_H

#include <cstdint>
#include <unordered_map>
#include <vector>

#include <godot_cpp/classes/global_constants.hpp>
#include <godot_cpp/classes/material.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/classes/mesh_instance3d.hpp>
#include <godot_cpp/classes/multi_mesh.hpp>
#include <godot_cpp/classes/multi_mesh_instance3d.hpp>
#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/classes/packed_scene.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/node_path.hpp>
#include <godot_cpp/variant/string.hpp>
#include <godot_cpp/variant/string_name.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/variant.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include "sim_state.h"

namespace godot {

// BubbleLODManager
//
// Simulation-LOD bubble manager:
//   - Every spawned entity always has a slot in SimState (flat SoA planes).
//   - FROZEN entities exist only as numbers; they integrate at sim_tick_hz.
//   - ACTIVE entities own a pooled Node3D inside the activate radius.
//   - Hysteresis: activation <= activate_radius, deactivation > deactivate_radius.
//   - Activation is budgeted per tick and processes nearest entities first.
//
// The manager never pre-assigns nodes on spawn(). Nodes are only taken from the
// per-archetype pool during a tick, which keeps 10k+ spawns cheap.
class BubbleLODManager : public Node {
	GDCLASS(BubbleLODManager, Node)

public:
	BubbleLODManager();
	~BubbleLODManager() override;

	// Exported properties.
	void set_activate_radius(double p_radius);
	double get_activate_radius() const { return activate_radius_; }

	void set_deactivate_radius(double p_radius);
	double get_deactivate_radius() const { return deactivate_radius_; }

	void set_sim_tick_hz(double p_hz);
	double get_sim_tick_hz() const { return sim_tick_hz_; }

	void set_spawn_budget_per_frame(int p_budget);
	int get_spawn_budget_per_frame() const { return spawn_budget_per_frame_; }

	void set_player_path(const NodePath &p_path) { player_path_ = p_path; }
	NodePath get_player_path() const { return player_path_; }

	void set_pool_allow_grow(bool p_allow) { pool_allow_grow_ = p_allow; }
	bool get_pool_allow_grow() const { return pool_allow_grow_; }

	// Hard cap on live pooled nodes across all archetypes. 0 disables the cap
	// (the pre-M3 behavior); pool_allow_grow must also be true to allocate
	// beyond the prewarmed pools.
	void set_pool_max_size(int p_max);
	int get_pool_max_size() const { return pool_max_size_; }

	// When false (default), the simulation tick is skipped while the SceneTree
	// is paused or Engine.time_scale is zero. Set true for cutscenes/menus that
	// want frozen entities to keep moving.
	void set_simulate_when_paused(bool p_enabled) { simulate_when_paused_ = p_enabled; }
	bool get_simulate_when_paused() const { return simulate_when_paused_; }

	// Optional T1 far-visual band: FROZEN entities with
	// activate_radius < dist <= far_visual_radius are streamed into one
	// MultiMeshInstance3D per visible static MeshInstance3D in the archetype
	// scene (one layer for the common single-mesh scene). 0 (or <=
	// activate_radius) disables it.
	void set_far_visual_radius(double p_radius);
	double get_far_visual_radius() const { return far_visual_radius_; }

	// Public API (names/semantics are relied on by demo/test/run_tests.gd).
	// Optional far_proxies maps a visible source MeshInstance3D's NodePath
	// (relative to the archetype root, "." for the root itself) to an authored
	// far-visual proxy Mesh. Missing entries fall back to the source mesh.
	void register_archetype(const StringName &p_name, const Ref<PackedScene> &p_scene, int p_pool_size,
			const Dictionary &p_far_proxies = Dictionary());
	int64_t spawn(const StringName &p_archetype, const Vector3 &p_position, double p_rotation_y);
	bool despawn(int64_t p_handle);
	Dictionary get_state(int64_t p_handle) const;
	bool set_entity_velocity(int64_t p_handle, const Vector3 &p_velocity);
	// Optional opaque per-entity payload, keyed by generational handle. It is
	// captured/restored by optional archetype script hooks and serialized as
	// data-only Variants in save_world(). set_entity_payload() rejects
	// non-data payloads (Object, Callable, Signal, RID, cyclic containers) and
	// returns false; null erases the payload. Cleared on spawn/despawn.
	bool set_entity_payload(int64_t p_handle, const Variant &p_payload);
	Variant get_entity_payload(int64_t p_handle) const;
	Array query_radius(const Vector3 &p_center, double p_radius) const;
	Dictionary debug_stats() const;
	void debug_set_focus(const Vector3 &p_position);
	void debug_force_tick(double p_delta);
	// Optional stage-level timings for the latest simulation tick. Disabled by
	// default; disabling or enabling clears the recorded stage values.
	void set_profiling_enabled(bool p_enabled);
	bool is_profiling_enabled() const { return profiling_enabled_; }
	Dictionary get_stage_profile() const;
	Error save_world(const String &p_path);
	Error load_world(const String &p_path);

	// Virtuals bound by godot-cpp's Node::register_virtuals(); they must be
	// public because the base-class binder takes their addresses.
	void _ready() override;
	void _physics_process(double p_delta) override;

protected:
	static void _bind_methods();
	void _notification(int p_what);

private:
	struct ArchetypeRuntime {
		uint32_t id = 0;
		StringName name;
		Ref<PackedScene> scene;
		std::vector<ObjectID> pool;

		// Authored root-node defaults captured from a fresh scene instance.
		// BubbleLOD owns slot position/yaw at activation; pitch/roll/scale,
		// visibility and process mode reset to these defaults for every reuse.
		Transform3D baseline_transform;
		real_t baseline_yaw = 0.0;
		bool baseline_visible = true;
		int32_t baseline_process_mode = 0; // Node::PROCESS_MODE_INHERIT

		// One far-rendering layer per visible static MeshInstance3D in the
		// archetype scene. The layer transform is the mesh instance's
		// accumulated transform relative to the archetype root (excluding the
		// root's own baseline transform, which is applied per entity).
		struct FarLayer {
			Transform3D transform;
			Ref<Mesh> mesh;
			AABB local_bounds;
			Ref<Material> material_override;
			Ref<Material> material_overlay;
			Ref<MultiMesh> multimesh;
			ObjectID instance_id;
			PackedFloat32Array buffer;
			uint32_t capacity = 0;
			// Conservative bounds retained for incremental dirty updates. Raw
			// union is stored; custom AABB upload adds the existing 0.01 guard.
			// Exact-bounds rebuilds reset the growth tracking fields.
			AABB bounds;
			bool has_bounds = false;
			double exact_bounds_diagonal = 0.0;
			uint32_t dirty_bounds_updates = 0;
			// Deterministic source identity and configured proxy (null when the
			// layer falls back to its source mesh). The proxy resource is kept
			// for registration-configuration equality checks; `mesh` is the
			// final rendered mesh (source, proxy, or material-baked proxy copy).
			NodePath source_path;
			Ref<Mesh> proxy_mesh;
		};

		// Optional T1 far visual, extracted from the fresh probe instance at
		// registration. Entities in the band are shared by every layer.
		std::vector<FarLayer> far_layers;
		// Persistent far-band membership (when far_membership_valid_ is true)
		// and per-tick incremental dirty members (runtime scratch only).
		std::vector<uint32_t> far_indices;
		std::vector<uint32_t> dirty_far_indices;
	};

	struct ActivationCandidate {
		uint32_t index = 0;
		uint64_t spawn_serial = 0;
		float distance_sq = 0.0f;
	};

	Node *ensure_pool_root();
	Node3D *instantiate_archetype(const ArchetypeRuntime &p_archetype);
	Node3D *acquire_node(uint32_t p_archetype_id, bool &r_exhausted);
	void park_node(Node3D *p_node);
	void release_node(uint32_t p_index, Node3D *p_node, bool p_capture_payload);
	void reset_parked_transform(Node3D *p_node, const ArchetypeRuntime &p_archetype);
	void capture_entity_payload(uint32_t p_index, Object *p_node);
	void reset_entity_hook(Object *p_node);
	void restore_entity_payload(uint32_t p_index, Object *p_node);
	void set_payload_internal(uint32_t p_index, const Variant &p_payload);
	void clear_payload_internal(uint32_t p_index);
	void activate_index(uint32_t p_index, Node3D *p_node);
	real_t active_slot_yaw(uint32_t p_index, const Node3D *p_node) const;
	void connect_watchdog(uint32_t p_index, Node3D *p_node);
	void disconnect_watchdog(uint32_t p_index, Node3D *p_node);
	void mark_unsynced(uint32_t p_index);
	void pull_active_positions();
	bool resolve_focus(Vector3 &r_focus) const;
	void run_tick(float p_delta);
	void freeze_all_active();
	void clear_world();
	void sync_active_for_save();
	void reset_stage_profile();
	int live_node_count() const;
	bool extract_far_visual(ArchetypeRuntime &r_archetype, Node *p_root, const Dictionary &p_far_proxies);
	void collect_far_layers(ArchetypeRuntime &r_archetype, Node *p_node, Node *p_root,
			const Transform3D &p_parent_transform, bool p_ancestors_visible,
			std::vector<MeshInstance3D *> &r_source_instances);
	bool prepare_far_mesh(const Ref<Mesh> &p_target_mesh, const Ref<Mesh> &p_source_mesh,
			const MeshInstance3D *p_source_instance, bool p_is_proxy,
			Ref<Material> &r_material_override, Ref<Material> &r_material_overlay, Ref<Mesh> &r_final_mesh);
	MultiMeshInstance3D *far_layer_instance(const ArchetypeRuntime::FarLayer &p_layer) const;
	void ensure_far_instances(ArchetypeRuntime &r_archetype);
	void update_far_visuals(const Vector3 &p_focus);
	void hide_far_visuals(bool p_profile = false);
	void hide_far_visuals_if_needed(bool p_profile);
	double set_far_layer_visibility(MultiMeshInstance3D *p_instance, bool p_visible, bool p_profile);
	// Far-band runtime tracking (all runtime-only; not serialized).
	void invalidate_far_full();
	void ensure_far_runtime_capacity();
	void clear_moving_slot(uint32_t p_index);
	void refresh_slot_moving(uint32_t p_index);
	bool prune_moving_slots();
	void reset_far_runtime_tracking();
	bool validate_far_membership_invariant(const Vector3 &p_focus) const;
	bool validate_moving_slot_invariant() const;

	// Watchdog callback. Bound to both slot index and generation so a stale
	// connection cannot corrupt a recycled slot.
	void _on_node_tree_exiting(int64_t p_index, int64_t p_generation);

	// Exported properties.
	double activate_radius_ = 150.0;
	double deactivate_radius_ = 180.0;
	double sim_tick_hz_ = 30.0;
	int spawn_budget_per_frame_ = 24;
	NodePath player_path_;
	bool pool_allow_grow_ = true;
	int pool_max_size_ = 0;
	bool simulate_when_paused_ = false;
	double far_visual_radius_ = 450.0;

	// Simulation data.
	SimState sim_;
	std::unordered_map<uint32_t, ArchetypeRuntime> archetypes_;
	std::unordered_map<uint32_t, Node3D *> active_by_index_;
	std::unordered_map<uint32_t, Callable> watchdog_by_index_;
	std::unordered_map<uint32_t, Variant> entity_payloads_;
	ObjectID pool_root_id_;

	// Focus / tick bookkeeping.
	Vector3 debug_focus_;
	bool has_debug_focus_ = false;
	bool player_focus_was_valid_ = false;
	double accumulator_ = 0.0;
	int activations_last_tick_ = 0;
	int deactivations_last_tick_ = 0;
	float sim_ms_last_tick_ = 0.0f;
	bool despawn_in_progress_ = false;
	bool shutting_down_ = false;
	bool ticking_ = false;
	// True while a _bubble_lod_* state hook is executing. Hooks are state-only;
	// mutating manager APIs are refused re-entrantly so a hook cannot recycle
	// the slot or node whose transition is in progress.
	bool hook_call_active_ = false;

	// Optional stage profiling. All timers are populated only when
	// profiling_enabled_ is true, so normal builds pay only boolean checks.
	bool profiling_enabled_ = false;
	double prof_total_ms_ = 0.0;
	double prof_integration_ms_ = 0.0;
	double prof_activation_scan_ms_ = 0.0;
	double prof_activation_sort_ms_ = 0.0;
	double prof_node_acquire_ms_ = 0.0;
	double prof_activation_ms_ = 0.0;
	double prof_deactivation_ms_ = 0.0;
	double prof_far_collect_ms_ = 0.0;
	double prof_far_transform_bounds_ms_ = 0.0;
	double prof_far_upload_ms_ = 0.0;
	int64_t prof_far_layers_ = 0;
	int64_t prof_far_entities_ = 0;
	// Detailed far-band breakdown (all zeroed unless profiling_enabled_).
	double prof_far_reset_ms_ = 0.0;
	double prof_far_archetype_resolve_ms_ = 0.0;
	double prof_far_slot_collect_ms_ = 0.0;
	double prof_far_layer_prepare_ms_ = 0.0;
	double prof_far_transform_ms_ = 0.0;
	double prof_far_buffer_populate_ms_ = 0.0;
	double prof_far_bounds_ms_ = 0.0;
	double prof_far_buffer_grow_ms_ = 0.0;
	double prof_far_visible_count_ms_ = 0.0;
	double prof_far_buffer_upload_ms_ = 0.0;
	double prof_far_aabb_update_ms_ = 0.0;
	double prof_far_visibility_ms_ = 0.0;
	int64_t prof_slots_scanned_ = 0;
	int64_t prof_frozen_slots_scanned_ = 0;
	int64_t prof_dirty_entities_ = 0;
	int64_t prof_far_layers_total_ = 0;
	int64_t prof_transforms_written_ = 0;
	int64_t prof_multi_mesh_uploads_ = 0;
	int64_t prof_aabb_updates_ = 0;
	int64_t prof_buffer_reallocations_ = 0;
	int64_t prof_buffer_capacity_ = 0;
	int64_t prof_buffer_upload_bytes_ = 0;
	int64_t prof_visibility_writes_ = 0;
	int64_t prof_visibility_changes_ = 0;

	// Reused scratch buffers (no per-tick allocations once warmed up).
	std::vector<uint32_t> deactivate_scratch_;
	std::vector<ActivationCandidate> activation_scratch_;
	std::vector<uint32_t> exhausted_scratch_;
	// Profiling-only per-slot archetype resolution cache (pre-sized to capacity).
	std::vector<ArchetypeRuntime *> prof_slot_archetypes_;

	// Far-band runtime tracking (not saved). When far_membership_valid_ is true,
	// far_dense_index_[slot] is the exact dense index of that slot in its owning
	// archetype's far_indices vector, or -1 when the slot is not a far member.
	// Every far_indices entry has the matching unique positive dense index and
	// belongs to the owning archetype; duplicates/cross-archetype entries are
	// invalid. Structural changes invalidate membership until a full rebuild.
	bool far_full_rebuild_ = true;
	bool far_membership_valid_ = false;
	bool far_visuals_hidden_ = true;
	bool far_has_last_focus_ = false;
	Vector3 far_last_focus_;
	std::vector<int32_t> far_dense_index_;
	// FROZEN slots with non-zero velocity, maintained by every manager mutation
	// path that can change slot state or velocity (never edited by Rust itself).
	std::vector<int32_t> moving_slot_index_;
	std::vector<uint32_t> moving_slots_;
	// True between this tick's frozen integration and completion of
	// update_far_visuals(). During that window a frozen slot whose velocity is
	// cleared must remain in moving_slots_ until update_far_visuals() consumes
	// this tick's moved transform; retiring it immediately would lose the only
	// pending update for a slot whose position changed during integration.
	bool integration_completed_ = false;
	bool moving_retirement_pending_ = false;
	// Per-tick dirty-member root transform scratch (reused, not serialized).
	std::vector<Basis> far_dirty_root_basis_scratch_;
	std::vector<Vector3> far_dirty_root_origin_scratch_;
};

} // namespace godot

#endif // BUBBLE_LOD_MANAGER_H
