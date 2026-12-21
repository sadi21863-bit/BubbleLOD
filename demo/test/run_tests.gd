extends SceneTree
const FarCases = preload("res://test/far_visual_cases.gd")
const ProxyCases = preload("res://test/far_proxy_cases.gd")


## Test-only Mesh used to feed invalid AABB values into proxy bounds validation.
class BadBoundsMesh extends Mesh:
	var bounds: AABB = AABB(Vector3.ZERO, Vector3.ONE)

	func _get_aabb() -> AABB:
		return bounds

	func _get_surface_count() -> int:
		return 1

	func _surface_get_primitive_type(_surface: int) -> int:
		return Mesh.PRIMITIVE_TRIANGLES

	func _surface_get_material(_surface: int) -> Material:
		return null
## Headless test suite for the bubble_lod extension (BubbleLODManager).
## Run with:
##   godot --path demo --headless --script res://test/run_tests.gd
## Exits 0 on success, 1 on any failure. Covers T1-T28: spawn/activation,
## hysteresis, budget, pooling and the hard cap, watchdog, despawn/reuse,
## save/load/corruption/versioning/fuzzing, time-scale gating, velocity
## integration, focus-loss freeze-all, the far-visual band (layers, baked
## materials, transforms and mesh-extent bounds), the pooled-node lifecycle
## hooks/payload protocol, archetype re-registration rules, external deletion
## of manager helper nodes, non-uniform-baseline yaw preservation, optional
## stage profiling, authored per-layer far-visual proxies (NodePath matching,
## source material authority, proxy bounds, validation and reload), and
## Phase 2B-3 far-band dirty tracking/clean fast path, membership transitions,
## external recovery, load/clear and signal/hook mutation invalidation.
## The suite waits one process frame so the SceneTree root is inside the tree,
## then drives every transition explicitly via debug_set_focus() +
## debug_force_tick() (T15 awaits real frames to exercise the time policy).
## Spawned entities start with zero velocity unless a test sets one, so asserted
## distances stay exact.

var _fail: int = 0
var _exhausted: bool = false
var _captured_node: Node3D = null
var _activated_nodes: Dictionary = {}
var _focus_lost: bool = false
# T28 signal-driven mutation hooks.
var _t28_mgr: BubbleLODManager = null
var _t28_mode: String = ""
var _t28_vec: Vector3 = Vector3.ZERO
var _t28_spawned_handle: int = -1
var _t28_velocity_handle: int = 0
var _t28_deactivated_count: int = 0
var _t28_pool_zero_handle: int = 0
var _t28_pool_exhausted_seen: bool = false


func _check(cond: bool, name: String) -> void:
	if cond:
		print("[PASS] ", name)
	else:
		_fail += 1
		print("[FAIL] ", name)


func _on_exhausted(_arch: StringName) -> void:
	_exhausted = true


func _on_activated(index: int, _gen: int, node: Node3D) -> void:
	_captured_node = node
	_activated_nodes[index] = node


func _on_focus_lost() -> void:
	_focus_lost = true


func _t28_on_activated(_index: int, _gen: int, node: Node3D) -> void:
	_captured_node = node
	_activated_nodes[_index] = node
	if _t28_mode == "teleport":
		node.global_position = _t28_vec


func _t28_on_deactivated(_index: int, _gen: int) -> void:
	_t28_deactivated_count += 1
	if _t28_mode == "spawn":
		_t28_spawned_handle = int(_t28_mgr.spawn(&"dirty", _t28_vec, 0.4))
	elif _t28_mode == "velocity":
		if _t28_velocity_handle != 0:
			_t28_mgr.set_entity_velocity(_t28_velocity_handle, _t28_vec)


func _t28_on_pool_exhausted(_archetype: StringName) -> void:
	_t28_pool_exhausted_seen = true
	if _t28_mgr != null and _t28_pool_zero_handle != 0:
		_t28_mgr.set_entity_velocity(_t28_pool_zero_handle, Vector3.ZERO)


func _pool_free(mgr: BubbleLODManager, arch: StringName = &"w") -> int:
	var stats: Dictionary = mgr.debug_stats()
	var pools: Dictionary = stats.get("pool_free", {})
	return int(pools.get(arch, 0))


func _has_handle(handles: Array, handle: int) -> bool:
	for value in handles:
		if int(value) == handle:
			return true
	return false


# FNV-1a 64 over the payload, mirroring SimState::fnv1a() in src/sim_state.cpp.
# GDScript ints are 64-bit and multiply with two's-complement wrapping, so the
# unsigned C++ result compares equal as a signed bit pattern.
func _fnv1a(data: PackedByteArray) -> int:
	var hash: int = -3750763034362895579
	for byte in data:
		hash = (hash ^ byte) * 1099511628211
	return hash


func _write_bytes(path: String, data: PackedByteArray) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(data)
	file.close()


func _vec3_close(a: Vector3, b: Vector3, eps: float = 0.001) -> bool:
	return absf(a.x - b.x) <= eps and absf(a.y - b.y) <= eps and absf(a.z - b.z) <= eps


func _point_in_aabb(bounds: AABB, point: Vector3, eps: float = 0.05) -> bool:
	var minimum := bounds.position - Vector3.ONE * eps
	var maximum := bounds.position + bounds.size + Vector3.ONE * eps
	return (
		point.x >= minimum.x and point.x <= maximum.x
		and point.y >= minimum.y and point.y <= maximum.y
		and point.z >= minimum.z and point.z <= maximum.z
	)


func _multimesh_contains_origin(mm: MultiMesh, origin: Vector3, eps: float = 0.01) -> bool:
	if mm == null:
		return false
	var buffer: PackedFloat32Array = mm.get_buffer()
	var count: int = mm.visible_instance_count
	if count < 0 or buffer.size() < count * 12:
		return false
	for i in count:
		var base := i * 12
		var instance_origin := Vector3(buffer[base + 3], buffer[base + 7], buffer[base + 11])
		if instance_origin.distance_to(origin) <= eps:
			return true
	return false


func _xform_close(a: Transform3D, b: Transform3D, eps: float = 0.003) -> bool:
	if a.origin.distance_to(b.origin) > eps:
		return false
	return (
		a.basis.x.distance_to(b.basis.x) <= eps
		and a.basis.y.distance_to(b.basis.y) <= eps
		and a.basis.z.distance_to(b.basis.z) <= eps
	)


## Spawns an entity at pos, activates it under focus=pos, captures the active
## visible source mesh info, then moves focus to pos+offset so it freezes into
## the far band. Returns handle/node/active mesh descriptors for proxy tests.
func _proxy_freeze_cycle(mgr: BubbleLODManager, archetype: String, pos: Vector3,
		yaw: float, freeze_offset: Vector3 = Vector3(300.0, 0.0, 0.0)) -> Dictionary:
	_captured_node = null
	_activated_nodes.clear()
	var handle := int(mgr.spawn(archetype, pos, yaw))
	mgr.debug_set_focus(pos)
	mgr.debug_force_tick(1.0 / 30.0)
	var node: Node3D = _captured_node
	var active_info: Array = []
	if node != null:
		for entry in FarCases.visible_mesh_instances(node):
			var mesh_instance := entry as MeshInstance3D
			var materials: Array = []
			if mesh_instance.mesh != null:
				for surface in mesh_instance.mesh.get_surface_count():
					materials.append(mesh_instance.get_active_material(surface))
			active_info.append({
				"mesh": mesh_instance.mesh,
				"transform": mesh_instance.global_transform,
				"materials": materials,
			})
	mgr.debug_set_focus(pos + freeze_offset)
	mgr.debug_force_tick(1.0 / 30.0)
	return {"handle": handle, "node": node, "active": active_info}


func _u32_bytes(value: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(4)
	bytes.encode_u32(0, value)
	return bytes


# Walks the version 2 snapshot body up to and through the payload section so
# tests can inspect and craft payload records. Returns absolute byte offsets.
func _snapshot_payload_info(bytes: PackedByteArray) -> Dictionary:
	var pos := 24
	pos += 4  # capacity
	pos += 4  # alive_count
	pos += 8  # next_spawn_serial
	var archetype_count := bytes.decode_u32(pos)
	pos += 4
	for _i in range(archetype_count):
		var name_length := bytes.decode_u32(pos)
		pos += 4 + name_length
	var slot_count := bytes.decode_u32(pos)
	pos += 4
	pos += slot_count * 55  # serialized ColdMeta + position + velocity bytes
	var free_count := bytes.decode_u32(pos)
	pos += 4 + free_count * 4
	var payload_count_pos := pos
	var payload_count := bytes.decode_u32(pos)
	pos += 4
	var entries: Array = []
	for _i in range(payload_count):
		var entry_start := pos
		var index := bytes.decode_u32(pos)
		var length := bytes.decode_u32(pos + 4)
		var data_start := pos + 8
		entries.append({
			"start": entry_start,
			"index": index,
			"length": length,
			"data_start": data_start,
		})
		pos = data_start + length
	return {
		"payload_count_pos": payload_count_pos,
		"payload_count": payload_count,
		"entries": entries,
		"end": pos,
	}


func _initialize() -> void:
	# MainLoop._initialize() runs before the SceneTree root enters the tree, so
	# Node3D global transforms are invalid there. Run the suite after the first
	# frame, when the manager and its pooled nodes are inside the tree.
	process_frame.connect(_run_tests, CONNECT_ONE_SHOT)


func _run_tests() -> void:
	var mgr := BubbleLODManager.new()
	root.add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.spawn_budget_per_frame = 4
	mgr.pool_allow_grow = false
	mgr.register_archetype("w", load("res://Wanderer.tscn") as PackedScene, 8)

	# T1: spawn inserts FROZEN regardless of distance.
	var h := int(mgr.spawn("w", Vector3(1000, 0, 0), 0.0))
	_check(h != 0, "spawn returns nonzero handle")
	_check(mgr.get_state(h).get("state", "") == "frozen", "spawned entity starts frozen")
	_check(mgr.get_state(h).get("archetype", "") == "w", "archetype recorded")

	# T2: activation happens on tick once the focus is within activate_radius.
	mgr.debug_set_focus(Vector3(1050, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h).get("state", "") == "active", "entity activates when focus approaches")
	_check(int(mgr.debug_stats().get("activations_last_tick", -1)) == 1, "activation counter 1")

	# T3: hysteresis. Active entity at 160 m sits inside the (150, 180] ring and
	# must neither churn nor deactivate; only a jump past 180 m freezes it.
	mgr.debug_set_focus(Vector3(1160, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h).get("state", "") == "active", "hysteresis: 160 m stays active")
	_check(
		int(mgr.debug_stats().get("activations_last_tick", -1)) == 0
			and int(mgr.debug_stats().get("deactivations_last_tick", -1)) == 0,
		"churn == 0 at 160 m",
	)
	mgr.debug_set_focus(Vector3(1210, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h).get("state", "") == "frozen", "deactivates beyond deactivate_radius (210 m)")

	# T4: spawn budget caps activations per tick (budget 4; the "w" pool has
	# 8 nodes, growth disabled, so the limit really is the budget).
	for _i in range(10):
		mgr.spawn("w", Vector3(-500, 0, 0), 0.0)
	mgr.debug_set_focus(Vector3(-500, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(int(mgr.debug_stats().get("activations_last_tick", -1)) == 4, "budget limits activations to 4")

	# T5: pool exhaustion. "tiny" pool of 1 node, growth disabled; focus sits
	# on both spawns, so only the first candidate can activate, the second must
	# emit pool_exhausted and stay frozen (spawn must not pre-consume nodes).
	mgr.register_archetype("tiny", load("res://Wanderer.tscn") as PackedScene, 1)
	var h2 := int(mgr.spawn("tiny", Vector3(0, 0, 0), 0.0))
	var h3 := int(mgr.spawn("tiny", Vector3(0, 0, 0), 0.0))
	mgr.connect("pool_exhausted", Callable(self, "_on_exhausted"))
	mgr.debug_set_focus(Vector3(0, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(_exhausted, "pool_exhausted emitted on tiny pool")
	_check(mgr.get_state(h2).get("state", "") == "active", "first tiny entity activated")
	_check(mgr.get_state(h3).get("state", "") == "frozen", "second tiny entity stayed frozen")

	# T6: watchdog. Externally freeing an active node must leave the sim
	# consistent (no crash). Depending on implementation flavor the entity may
	# re-activate on a fresh pooled node, report unsynced, or freeze; any of
	# those is a consistent answer. Node capture across the re-activation is
	# deliberately not asserted.
	mgr.connect("entity_activated", Callable(self, "_on_activated"))
	var h4 := int(mgr.spawn("w", Vector3(100, 0, 0), 0.0))
	mgr.debug_set_focus(Vector3(100, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	if _captured_node != null:
		_captured_node.free()
		mgr.debug_force_tick(1.0 / 30.0)
		var s4 := String(mgr.get_state(h4).get("state", ""))
		_check(
			s4 == "active" or s4 == "unsynced" or s4 == "frozen",
			"watchdog: externally deleted node leaves consistent state",
		)
	else:
		_check(false, "watchdog: activation signal provided a node")

	# T7: spatial query finds entities near the origin (h2 active and h3 frozen
	# both sit at Vector3.ZERO, so any active/frozen-inclusive flavor passes).
	var q := mgr.query_radius(Vector3(0, 0, 0), 10.0)
	_check(q.size() >= 1, "query_radius finds entities near origin")

	# T8: pool reuse on deactivation. h4 (T6) may still own a "w" node, so drop
	# it first: the only "w" pool churn below is then the entity under test.
	# Deltas are used because T6 permanently lost one node to node.free().
	mgr.despawn(h4)
	var free8 := _pool_free(mgr)
	mgr.debug_set_focus(Vector3(4000, 0, 0))
	var h8 := int(mgr.spawn("w", Vector3(4000, 0, 0), 0.0))
	_check(_pool_free(mgr) == free8, "T8: spawn does not consume a node")
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h8).get("state", "") == "active", "T8: entity activates inside radius")
	_check(_pool_free(mgr) == free8 - 1, "T8: activation takes one pooled node")
	mgr.debug_set_focus(Vector3(-4000, 0, 0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h8).get("state", "") == "frozen", "T8: entity freezes beyond deactivate_radius")
	_check(_pool_free(mgr) == free8, "T8: deactivation returns the node to the pool")

	# T9: despawning an ACTIVE entity parks its node and invalidates the handle.
	var free9 := _pool_free(mgr)
	mgr.debug_set_focus(Vector3(8000, 0, 0))
	var h9 := int(mgr.spawn("w", Vector3(8000, 0, 0), 0.0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h9).get("state", "") == "active", "T9: entity active before despawn")
	var free9_active := _pool_free(mgr)
	_check(free9_active == free9 - 1, "T9: activation took one pooled node")
	_check(mgr.despawn(h9), "T9: despawn(active) returns true")
	_check(mgr.get_state(h9).is_empty(), "T9: despawned handle has no state")
	_check(not mgr.despawn(h9), "T9: second despawn returns false")
	_check(_pool_free(mgr) == free9_active + 1, "T9: despawn returns the node to the pool")

	# T10: despawning a FROZEN entity needs no node and clears spatial queries.
	var pos10 := Vector3(0, 9000, 0)
	var h10 := int(mgr.spawn("w", pos10, 0.0))
	_check(mgr.get_state(h10).get("state", "") == "frozen", "T10: far spawn stays frozen")
	_check(_has_handle(mgr.query_radius(pos10, 5.0), h10), "T10: query_radius sees frozen entity")
	var free10 := _pool_free(mgr)
	_check(mgr.despawn(h10), "T10: despawn(frozen) returns true")
	_check(mgr.get_state(h10).is_empty(), "T10: frozen despawn leaves no state")
	_check(not _has_handle(mgr.query_radius(pos10, 5.0), h10), "T10: query_radius drops despawned handle")
	_check(_pool_free(mgr) == free10, "T10: frozen despawn does not touch the pool")

	# T11: a recycled slot gets a new generation, so the old handle is rejected.
	var ha := int(mgr.spawn("w", Vector3(0, 0, 9000), 0.0))
	_check(mgr.despawn(ha), "T11: first handle despawns")
	var hb := int(mgr.spawn("w", Vector3(0, 0, 9000), 0.0))
	_check(ha != hb, "T11: slot reuse yields a different handle")
	_check(mgr.get_state(ha).is_empty(), "T11: stale handle rejected after reuse")
	var sb := mgr.get_state(hb)
	_check(
		not sb.is_empty() and String(sb.get("state", "")) == "frozen",
		"T11: reused slot is a fresh frozen entity",
	)

	# T12: versioned save/load round trip. Save with one ACTIVE entity, mutate
	# the world, load, and assert that handles/positions/states come back. A
	# second save must be byte-identical because ACTIVE is serialized as FROZEN
	# (nodes are not part of the snapshot).
	mgr.debug_set_focus(Vector3(12000, 0, 0))
	var h12 := int(mgr.spawn("w", Vector3(12000, 0, 0), 0.0))
	mgr.debug_force_tick(1.0 / 30.0)
	_check(mgr.get_state(h12).get("state", "") == "active", "T12: entity active before save")
	var save_total := int(mgr.debug_stats().get("total", -1))

	var save_a := "user://bubble_lod_test_a.bin"
	var save_b := "user://bubble_lod_test_b.bin"
	var corrupt_path := "user://bubble_lod_test_corrupt.bin"
	var version_path := "user://bubble_lod_test_version.bin"
	_check(mgr.save_world(save_a) == OK, "T12: save_world returns OK")
	var bytes_a := FileAccess.get_file_as_bytes(save_a)
	_check(bytes_a.size() > 24, "T12: save file contains a header and payload")

	# Mutate after the save: despawn a saved handle and spawn a new one.
	_check(mgr.despawn(hb), "T12: post-save despawn succeeds")
	var h12b := int(mgr.spawn("w", Vector3(500, 0, 0), 0.0))
	_check(h12b != 0 and mgr.get_state(h12b).get("state", "") == "frozen", "T12: post-save spawn is frozen")

	_check(mgr.load_world(save_a) == OK, "T12: load_world returns OK")
	_check(int(mgr.debug_stats().get("total", -1)) == save_total, "T12: load restores the entity count")
	_check(mgr.get_state(h12).get("state", "") == "frozen", "T12: loaded active entity is frozen")
	_check(not mgr.get_state(hb).is_empty(), "T12: load restores a post-save-despawned handle")
	_check(mgr.get_state(h12b).is_empty(), "T12: load drops an entity spawned after the save")
	_check(_has_handle(mgr.query_radius(Vector3(12000, 0, 0), 1.0), h12), "T12: loaded position is queryable")

	# Save/load/save byte equality.
	_check(mgr.save_world(save_b) == OK, "T12: second save_world returns OK")
	var bytes_b := FileAccess.get_file_as_bytes(save_b)
	_check(bytes_a == bytes_b, "T12: save -> load -> save is byte-identical")
	_check(mgr.save_world(save_a) == OK, "T12: overwrite save returns OK")

	# A single flipped payload byte must be rejected by the checksum, and the
	# live world must survive the failed load.
	var corrupt := bytes_a.duplicate()
	corrupt[corrupt.size() - 1] = corrupt[corrupt.size() - 1] ^ 0xFF
	var corrupt_file := FileAccess.open(corrupt_path, FileAccess.WRITE)
	corrupt_file.store_buffer(corrupt)
	corrupt_file.close()
	_check(mgr.load_world(corrupt_path) == ERR_FILE_CORRUPT, "T12: corrupt snapshot is rejected")
	_check(int(mgr.debug_stats().get("total", -1)) == save_total, "T12: failed load leaves the world intact")

	# A header version bump must be rejected before payload parsing.
	var bad_version := bytes_a.duplicate()
	bad_version.encode_u32(4, 99)
	var version_file := FileAccess.open(version_path, FileAccess.WRITE)
	version_file.store_buffer(bad_version)
	version_file.close()
	_check(mgr.load_world(version_path) == ERR_FILE_UNRECOGNIZED, "T12: unknown version is rejected")

	# The loaded archetype ids must be remapped onto the runtime pools, so a
	# normal spawn still works after the load.
	var h12c := int(mgr.spawn("w", Vector3(13000, 0, 0), 0.0))
	_check(h12c != 0 and mgr.get_state(h12c).get("state", "") == "frozen", "T12: spawn works after load")

	for path in [save_a, save_b, corrupt_path, version_path]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


	# T13: spawning an unregistered archetype is rejected with a zero handle.
	_check(int(mgr.spawn("does_not_exist", Vector3.ZERO, 0.0)) == 0, "T13: invalid spawn returns 0")

	# T14: pool_max_size is a hard cap when a pool is empty and growth is
	# allowed. One node can be created; the second activation fails and emits
	# pool_exhausted instead of instantiating without bound.
	_exhausted = false
	var cap_mgr := BubbleLODManager.new()
	root.add_child(cap_mgr)
	cap_mgr.activate_radius = 150.0
	cap_mgr.deactivate_radius = 180.0
	cap_mgr.spawn_budget_per_frame = 8
	cap_mgr.pool_allow_grow = true
	cap_mgr.pool_max_size = 1
	cap_mgr.register_archetype("cap", load("res://Wanderer.tscn") as PackedScene, 0)
	cap_mgr.connect("pool_exhausted", Callable(self, "_on_exhausted"))
	var c1 := int(cap_mgr.spawn("cap", Vector3.ZERO, 0.0))
	var c2 := int(cap_mgr.spawn("cap", Vector3.ZERO, 0.0))
	cap_mgr.debug_set_focus(Vector3.ZERO)
	cap_mgr.debug_force_tick(1.0 / 30.0)
	_check(_exhausted, "T14: pool_max_size emits pool_exhausted")
	var s1 := String(cap_mgr.get_state(c1).get("state", ""))
	var s2 := String(cap_mgr.get_state(c2).get("state", ""))
	_check(
		(s1 == "active" and s2 == "frozen") or (s2 == "active" and s1 == "frozen"),
		"T14: cap allows exactly one active node",
	)
	cap_mgr.free()

	# T15: time policy. With Engine.time_scale == 0 and the default
	# simulate_when_paused=false, the regular physics path must not tick; after
	# restoring the scale, the same entity activates without intervention.
	var pause_mgr := BubbleLODManager.new()
	root.add_child(pause_mgr)
	pause_mgr.activate_radius = 150.0
	pause_mgr.deactivate_radius = 180.0
	pause_mgr.sim_tick_hz = 240.0
	pause_mgr.spawn_budget_per_frame = 4
	pause_mgr.register_archetype("p", load("res://Wanderer.tscn") as PackedScene, 4)
	var hp := int(pause_mgr.spawn("p", Vector3.ZERO, 0.0))
	pause_mgr.debug_set_focus(Vector3.ZERO)
	Engine.time_scale = 0.0
	for _i in range(8):
		await process_frame
	_check(pause_mgr.get_state(hp).get("state", "") == "frozen", "T15: time_scale 0 gates the tick")
	Engine.time_scale = 1.0
	for _i in range(8):
		await process_frame
	_check(pause_mgr.get_state(hp).get("state", "") == "active", "T15: tick resumes at time_scale 1")
	pause_mgr.free()

	# T16: velocity API. A frozen entity integrates velocity * delta; an
	# invalid handle is rejected. The focus is far away so activation cannot
	# interfere with the position assertion.
	var hv := int(mgr.spawn("w", Vector3(-20000, 0, 0), 0.0))
	_check(mgr.set_entity_velocity(hv, Vector3(12, 0, 0)), "T16: set_entity_velocity accepts a live handle")
	_check(not mgr.set_entity_velocity(0, Vector3.ZERO), "T16: invalid handle rejected")
	mgr.debug_set_focus(Vector3(20000, 0, 0))
	mgr.debug_force_tick(1.0)
	var pv: Vector3 = mgr.get_state(hv).get("position", Vector3.ZERO)
	var vv: Vector3 = mgr.get_state(hv).get("velocity", Vector3.ZERO)
	_check(is_equal_approx(pv.x, -19988.0), "T16: frozen integration applies velocity * delta")
	_check(vv.is_equal_approx(Vector3(12, 0, 0)), "T16: velocity is persisted in the state")
	mgr.despawn(hv)

	# T17: losing the configured player node freezes every active entity and
	# emits focus_lost exactly once.
	var player_node := Node3D.new()
	root.add_child(player_node)
	player_node.global_position = Vector3(0, 0, 30000)
	var fm := BubbleLODManager.new()
	root.add_child(fm)
	fm.activate_radius = 150.0
	fm.deactivate_radius = 180.0
	fm.spawn_budget_per_frame = 4
	fm.register_archetype("f", load("res://Wanderer.tscn") as PackedScene, 2)
	fm.player_path = fm.get_path_to(player_node)
	var hf := int(fm.spawn("f", Vector3(0, 0, 30000), 0.0))
	fm.debug_force_tick(1.0 / 30.0)
	_check(fm.get_state(hf).get("state", "") == "active", "T17: player focus activates entity")
	_focus_lost = false
	fm.connect("focus_lost", Callable(self, "_on_focus_lost"))
	player_node.free()
	fm.debug_force_tick(1.0 / 30.0)
	_check(_focus_lost, "T17: focus_lost emitted when the player vanishes")
	_check(fm.get_state(hf).get("state", "") == "frozen", "T17: focus loss freezes active entities")
	fm.free()

	# T18: far-visual band. 100 m activates (<= activate_radius), 300 m is in
	# the far band, 1000 m is hidden. Disabling the radius clears the band.
	var far_mgr := BubbleLODManager.new()
	root.add_child(far_mgr)
	far_mgr.activate_radius = 150.0
	far_mgr.deactivate_radius = 180.0
	far_mgr.far_visual_radius = 450.0
	far_mgr.spawn_budget_per_frame = 4
	far_mgr.register_archetype("far", load("res://Wanderer.tscn") as PackedScene, 1)
	far_mgr.spawn("far", Vector3(100, 0, 0), 0.0)
	far_mgr.spawn("far", Vector3(300, 0, 0), 0.0)
	far_mgr.spawn("far", Vector3(1000, 0, 0), 0.0)
	far_mgr.debug_set_focus(Vector3.ZERO)
	far_mgr.debug_force_tick(1.0 / 30.0)
	_check(int(far_mgr.debug_stats().get("far_visual", -1)) == 1, "T18: only the middle band is far-visible")
	far_mgr.far_visual_radius = 0.0
	far_mgr.debug_force_tick(1.0 / 30.0)
	_check(int(far_mgr.debug_stats().get("far_visual", -1)) == 0, "T18: far_visual_radius 0 disables the band")
	far_mgr.free()

	# T19: snapshot robustness. The header must spell "HYSM"; the C++ FNV-1a
	# checksum must match a GDScript mirror; random truncations/bit flips/byte
	# overwrites must all be rejected; and a crafted "capacity bomb" header must
	# be rejected from the header alone instead of reserving planes for a huge
	# claimed capacity.
	var fuzz_base := "user://bubble_lod_test_fuzz_base.bin"
	var fuzz_mutated := "user://bubble_lod_test_fuzz_mutated.bin"
	var fuzz_bomb := "user://bubble_lod_test_fuzz_bomb.bin"
	_check(mgr.save_world(fuzz_base) == OK, "T19: save baseline returns OK")
	var base_bytes := FileAccess.get_file_as_bytes(fuzz_base)
	var fuzz_total := int(mgr.debug_stats().get("total", -1))
	_check(
		base_bytes.slice(0, 4) == PackedByteArray([0x48, 0x59, 0x53, 0x4D]),
		"T19: snapshot magic is HYSM"
	)
	var base_payload := base_bytes.slice(24)
	var stored_checksum := base_bytes.decode_u64(16)
	var computed_checksum := _fnv1a(base_payload)
	_check(
		computed_checksum == stored_checksum,
		"T19: GDScript FNV-1a matches the stored checksum"
	)

	var rng := RandomNumberGenerator.new()
	rng.seed = 0xB0BB1E
	var all_rejected := true
	for i in 48:
		var mutated := base_bytes.duplicate()
		match i % 3:
			0:
				mutated.resize(rng.randi_range(0, base_bytes.size() - 1))
			1:
				var flip := rng.randi_range(0, mutated.size() - 1)
				mutated[flip] = mutated[flip] ^ (1 << rng.randi_range(0, 7))
			_:
				var at := rng.randi_range(0, mutated.size() - 8)
				for j in 8:
					mutated[at + j] = rng.randi_range(0, 255)
		_write_bytes(fuzz_mutated, mutated)
		if mgr.load_world(fuzz_mutated) == OK:
			all_rejected = false
	_check(all_rejected, "T19: 48 random mutations are all rejected")
	_check(
		int(mgr.debug_stats().get("total", -1)) == fuzz_total,
		"T19: failed fuzz loads leave the world intact"
	)

	var bomb_payload := PackedByteArray()
	bomb_payload.resize(24)
	bomb_payload.encode_u32(0, 1000000)  # claimed capacity
	bomb_payload.encode_u32(4, 0)  # alive
	bomb_payload.encode_u64(8, 1)  # next spawn serial
	bomb_payload.encode_u32(16, 0)  # archetype count
	bomb_payload.encode_u32(20, 1000000)  # slot count must equal capacity
	var bomb := PackedByteArray()
	bomb.resize(24)
	bomb.encode_u32(0, 0x4D535948)
	bomb.encode_u32(4, 1)
	bomb.encode_u64(8, bomb_payload.size())
	bomb.encode_u64(16, _fnv1a(bomb_payload))
	bomb.append_array(bomb_payload)
	_write_bytes(fuzz_bomb, bomb)
	_check(mgr.load_world(fuzz_bomb) == ERR_FILE_CORRUPT, "T19: capacity bomb is rejected")
	_check(
		int(mgr.debug_stats().get("total", -1)) == fuzz_total,
		"T19: capacity bomb leaves the world intact"
	)
	_check(
		int(mgr.spawn("w", Vector3(14000, 0, 0), 0.0)) != 0,
		"T19: spawning still works after fuzzing"
	)

	for path in [fuzz_base, fuzz_mutated, fuzz_bomb]:
		DirAccess.remove_absolute(path)

	# T20: pooled-node lifecycle (P0-1). A fresh archetype root captures its
	# authored baseline. Activating entity A applies slot position/yaw and the
	# baseline pitch/roll/scale; mutating the live node and deactivating it
	# exports a payload through _bubble_lod_capture_state and resets game state
	# through _bubble_lod_reset_state. Reusing the node for B must start clean;
	# reactivating A must restore its payload.
	var probe_scene := load("res://test/lifecycle_probe.tscn") as PackedScene
	var probe_baseline_node := probe_scene.instantiate() as Node3D
	var probe_base_transform := probe_baseline_node.transform
	var probe_base_rotation := probe_baseline_node.rotation
	var probe_base_scale := probe_baseline_node.scale
	probe_baseline_node.free()

	var pm := BubbleLODManager.new()
	root.add_child(pm)
	pm.activate_radius = 150.0
	pm.deactivate_radius = 180.0
	pm.spawn_budget_per_frame = 4
	pm.far_visual_radius = 0.0
	pm.pool_allow_grow = false
	pm.register_archetype("probe", probe_scene, 1)
	pm.connect("entity_activated", Callable(self, "_on_activated"))

	_captured_node = null
	var probe_ha := int(pm.spawn("probe", Vector3(10, 0, 0), 0.5))
	pm.debug_set_focus(Vector3(10, 0, 0))
	pm.debug_force_tick(1.0 / 30.0)
	var probe_node_a: Variant = _captured_node
	_check(
		probe_node_a != null and pm.get_state(probe_ha).get("state", "") == "active",
		"T20: A activates on the sole pooled probe node"
	)
	_check(
		probe_node_a != null
			and _vec3_close(probe_node_a.global_position, Vector3(10, 0, 0))
			and _vec3_close(
				probe_node_a.rotation,
				Vector3(probe_base_rotation.x, 0.5, probe_base_rotation.z)
			)
			and _vec3_close(probe_node_a.scale, probe_base_scale),
		"T20: activation applies slot position/yaw and authored baseline pitch/roll/scale"
	)
	_check(
		probe_node_a != null
			and probe_node_a.restore_calls == 1
			and probe_node_a.last_restore_handle == probe_ha
			and probe_node_a.last_restored_payload == null,
		"T20: first activation calls restore with a null payload"
	)

	# Mutate A's node-owned channels (transform + script state).
	if probe_node_a != null:
		probe_node_a.rotation = Vector3(0.9, 0.5, -0.4)
		probe_node_a.scale = Vector3(2.0, 2.0, 2.0)
		probe_node_a.visible = false
		probe_node_a.process_mode = Node.PROCESS_MODE_ALWAYS
		probe_node_a.health = 37
		probe_node_a.inventory = {"key": 2}
		probe_node_a.animation_state = "run"
		probe_node_a.animation_position = 1.25
		probe_node_a.physics_velocity = Vector3(1, 2, 3)
		# A reentrant mutating call from the reset hook must be refused.
		probe_node_a.manager = pm
		probe_node_a.reentrant_enabled = true

	var total_t20 := int(pm.debug_stats().get("total", -1))
	pm.debug_set_focus(Vector3(1000, 0, 0))
	pm.debug_force_tick(1.0 / 30.0)
	_check(
		pm.get_state(probe_ha).get("state", "") == "frozen" and _pool_free(pm, &"probe") == 1,
		"T20: A deactivates and returns its node to the pool"
	)
	_check(
		probe_node_a != null
			and probe_node_a.capture_calls == 1
			and probe_node_a.last_capture_handle == probe_ha
			and probe_node_a.reset_calls == 1,
		"T20: deactivation captures A before running the reset hook"
	)
	_check(
		probe_node_a != null
			and probe_node_a.reentrant_spawn_result == 0
			and int(pm.debug_stats().get("total", -1)) == total_t20,
		"T20: mutating manager APIs are refused while a state hook is running"
	)
	var saved_a_raw = pm.get_entity_payload(probe_ha)
	_check(saved_a_raw is Dictionary, "T20: capture hook stores a dictionary payload")
	var saved_a: Dictionary = saved_a_raw if saved_a_raw is Dictionary else {}
	var saved_velocity: Vector3 = saved_a.get("physics_velocity", Vector3.ZERO)
	var saved_scale: Vector3 = saved_a.get("scale", Vector3.ZERO)
	_check(
		saved_a_raw is Dictionary
			and int(saved_a.get("health", -1)) == 37
			and saved_a.get("inventory", {}) == {"key": 2}
			and saved_a.get("animation_state", "") == "run"
			and is_equal_approx(float(saved_a.get("animation_position", -1.0)), 1.25)
			and saved_velocity.is_equal_approx(Vector3(1, 2, 3))
			and is_equal_approx(float(saved_a.get("pitch", -1.0)), 0.9)
			and is_equal_approx(float(saved_a.get("roll", -1.0)), -0.4)
			and saved_scale.is_equal_approx(Vector3(2, 2, 2)),
		"T20: capture hook exports A's transform channels and script state"
	)
	_check(
		probe_node_a != null
			and not probe_node_a.visible
			and probe_node_a.process_mode == Node.PROCESS_MODE_DISABLED
			and not probe_node_a.top_level
			and probe_node_a.get_parent().name == &"PoolRoot"
			and probe_node_a.transform.is_equal_approx(probe_base_transform),
		"T20: parked node is hidden, disabled, not top-level, and reset to baseline transform"
	)
	_check(
		probe_node_a != null
			and probe_node_a.health == 100
			and probe_node_a.inventory.is_empty()
			and probe_node_a.animation_state == ""
			and is_equal_approx(probe_node_a.animation_position, 0.0)
			and probe_node_a.physics_velocity.is_equal_approx(Vector3.ZERO),
		"T20: reset hook clears game-owned state on deactivation"
	)

	_captured_node = null
	var probe_hb := int(pm.spawn("probe", Vector3(400, 0, 0), -0.3))
	pm.debug_set_focus(Vector3(400, 0, 0))
	pm.debug_force_tick(1.0 / 30.0)
	var probe_node_b: Variant = _captured_node
	_check(
		probe_node_b == probe_node_a
			and pm.get_state(probe_hb).get("state", "") == "active"
			and pm.get_state(probe_ha).get("state", "") == "frozen",
		"T20: B reuses A's pooled node instance"
	)
	_check(
		probe_node_b != null
			and probe_node_b.health == 100
			and probe_node_b.inventory.is_empty()
			and probe_node_b.animation_state == ""
			and is_equal_approx(probe_node_b.animation_position, 0.0)
			and probe_node_b.physics_velocity.is_equal_approx(Vector3.ZERO)
			and probe_node_b.visible
			and probe_node_b.process_mode == Node.PROCESS_MODE_INHERIT
			and _vec3_close(probe_node_b.global_position, Vector3(400, 0, 0))
			and _vec3_close(
				probe_node_b.rotation,
				Vector3(probe_base_rotation.x, -0.3, probe_base_rotation.z)
			)
			and _vec3_close(probe_node_b.scale, probe_base_scale),
		"T20: B starts from a clean archetype baseline with none of A's state"
	)
	_check(
		probe_node_b != null
			and probe_node_b.restore_calls == 2
			and probe_node_b.last_restore_handle == probe_hb
			and probe_node_b.last_restored_payload == null,
		"T20: B's restore hook receives a null payload"
	)

	_captured_node = null
	pm.debug_set_focus(Vector3(10, 0, 0))
	pm.debug_force_tick(1.0 / 30.0)
	var probe_node_a2: Variant = _captured_node
	_check(
		pm.get_state(probe_ha).get("state", "") == "active"
			and pm.get_state(probe_hb).get("state", "") == "frozen"
			and probe_node_a2 == probe_node_a,
		"T20: moving focus back reactivates A on the same pooled node"
	)
	_check(
		probe_node_a2 != null
			and probe_node_a2.restore_calls == 3
			and probe_node_a2.last_restore_handle == probe_ha
			and probe_node_a2.health == 37
			and probe_node_a2.inventory == {"key": 2}
			and probe_node_a2.animation_state == "run"
			and is_equal_approx(probe_node_a2.animation_position, 1.25)
			and probe_node_a2.physics_velocity.is_equal_approx(Vector3(1, 2, 3))
			and _vec3_close(probe_node_a2.global_position, Vector3(10, 0, 0))
			and _vec3_close(probe_node_a2.rotation, Vector3(0.9, 0.5, -0.4))
			and _vec3_close(probe_node_a2.scale, Vector3(2, 2, 2)),
		"T20: reactivating A restores its payload and transform channels"
	)

	# Despawning an active entity also runs the reset hook and clears its
	# payload; the recycled slot and pooled node start clean for C.
	if probe_node_a2 != null:
		probe_node_a2.health = 55
	_check(pm.despawn(probe_ha), "T20: despawn(active probe) succeeds")
	_check(
		probe_node_a2 != null
			and probe_node_a2.reset_calls == 3
			and probe_node_a2.health == 100
			and pm.get_entity_payload(probe_ha) == null
			and _pool_free(pm, &"probe") == 1,
		"T20: despawn runs the reset hook, clears payload, and parks the node"
	)
	_captured_node = null
	var probe_hc := int(pm.spawn("probe", Vector3(10, 0, 0), 0.25))
	pm.debug_force_tick(1.0 / 30.0)
	var probe_node_c: Variant = _captured_node
	_check(
		probe_hc != probe_ha
			and probe_node_c == probe_node_a2
			and probe_node_c != null
			and probe_node_c.health == 100
			and probe_node_c.restore_calls == 4
			and probe_node_c.last_restore_handle == probe_hc
			and probe_node_c.last_restored_payload == null
			and _vec3_close(
				probe_node_c.rotation,
				Vector3(probe_base_rotation.x, 0.25, probe_base_rotation.z)
			)
			and _vec3_close(probe_node_c.scale, probe_base_scale),
		"T20: recycled slot gets a fresh handle, null payload, and archetype baseline"
	)
	# A capture hook returning a non-data payload is rejected and clears the
	# stored payload instead of persisting an Object placeholder.
	if probe_node_c != null:
		probe_node_c.capture_returns_object = true
	pm.debug_set_focus(Vector3(1000, 0, 0))
	pm.debug_force_tick(1.0 / 30.0)
	_check(
		pm.get_state(probe_hc).get("state", "") == "frozen"
			and probe_node_c != null
			and probe_node_c.capture_calls == 3
			and probe_node_c.reset_calls == 4
			and pm.get_entity_payload(probe_hc) == null
			and _pool_free(pm, &"probe") == 1,
		"T20: non-data capture hook result is rejected and clears the stored payload"
	)
	if probe_node_c != null:
		probe_node_c.capture_returns_object = false
	_captured_node = null
	pm.debug_set_focus(Vector3(10, 0, 0))
	pm.debug_force_tick(1.0 / 30.0)
	var probe_node_c2: Variant = _captured_node
	_check(
		probe_node_c2 != null
			and probe_node_c2.restore_calls == 5
			and probe_node_c2.last_restore_handle == probe_hc
			and probe_node_c2.last_restored_payload == null
			and probe_node_c2.health == 100
			and _vec3_close(
				probe_node_c2.rotation,
				Vector3(probe_base_rotation.x, 0.25, probe_base_rotation.z)
			)
			and _vec3_close(probe_node_c2.scale, probe_base_scale),
		"T20: after a rejected capture the entity reactivates with a null payload baseline"
	)
	pm.free()

	# T21: opaque per-entity payload API and persistence (P0-1 part 2).
	# Payloads are keyed by generational handle, cleared on spawn/despawn,
	# restored before entity_activated, and serialized as a versioned data-only
	# section (save format 2; version 1 snapshots remain readable).
	var sm := BubbleLODManager.new()
	root.add_child(sm)
	sm.activate_radius = 150.0
	sm.deactivate_radius = 180.0
	sm.spawn_budget_per_frame = 4
	sm.far_visual_radius = 0.0
	sm.pool_allow_grow = false
	sm.register_archetype("probe", probe_scene, 1)
	sm.register_archetype("plain", load("res://Wanderer.tscn") as PackedScene, 1)
	sm.connect("entity_activated", Callable(self, "_on_activated"))

	_check(not sm.set_entity_payload(0, {"x": 1}), "T21: set_entity_payload rejects handle 0")
	_check(not sm.set_entity_payload(-7, {"x": 1}), "T21: set_entity_payload rejects negative handle")
	_check(sm.get_entity_payload(0) == null, "T21: get_entity_payload on invalid handle is null")
	var plain1 := int(sm.spawn("plain", Vector3(40, 0, 0), 0.0))
	var api_payload := {
		"hp": 5,
		"tags": ["a", "b"],
		"v": Vector3(1, 2, 3),
		"nested": {"ok": true},
	}
	_check(sm.set_entity_payload(plain1, api_payload), "T21: set_entity_payload accepts a live handle")
	_check(sm.get_entity_payload(plain1) == api_payload, "T21: get_entity_payload round-trips data types")
	_check(
		sm.set_entity_payload(plain1, false)
			and typeof(sm.get_entity_payload(plain1)) == TYPE_BOOL
			and sm.get_entity_payload(plain1) == false,
		"T21: falsy non-nil payloads stay stored instead of clearing"
	)
	_check(
		sm.set_entity_payload(plain1, null) and sm.get_entity_payload(plain1) == null,
		"T21: setting null erases a payload"
	)
	_check(sm.set_entity_payload(plain1, {"keep": 1}), "T21: payload set again before despawn")
	_check(sm.despawn(plain1), "T21: payload test entity despawns")
	_check(sm.get_entity_payload(plain1) == null, "T21: despawn clears payload for stale handle")
	var plain2 := int(sm.spawn("plain", Vector3(4000, 0, 0), 0.0))
	_check(
		plain2 != plain1 and sm.get_entity_payload(plain2) == null,
		"T21: recycled slot starts without the old slot's payload"
	)
	_check(not sm.set_entity_payload(plain1, {"stale": true}), "T21: stale handle rejected on set_entity_payload")
	_check(sm.get_entity_payload(plain1) == null, "T21: stale handle reads as null payload")

	# Seed a pre-activation payload on a frozen probe entity; activation's
	# restore hook must apply it before the entity_activated signal.
	var initial_restore := {
		"health": 12,
		"inventory": {"gem": 3},
		"animation_state": "idle",
		"animation_position": 0.5,
		"physics_velocity": Vector3(0, 1, 0),
		"pitch": 0.25,
		"roll": -0.1,
		"scale": Vector3(1.5, 1.5, 1.5),
	}
	var ha21 := int(sm.spawn("probe", Vector3(20, 0, 0), 0.7))
	_check(sm.set_entity_payload(ha21, initial_restore), "T21: pre-activation payload stored")
	_captured_node = null
	sm.debug_set_focus(Vector3(20, 0, 0))
	sm.debug_force_tick(1.0 / 30.0)
	var pnode: Variant = _captured_node
	_check(
		pnode != null
			and sm.get_state(ha21).get("state", "") == "active"
			and pnode.restore_calls == 1
			and pnode.last_restore_handle == ha21
			and pnode.health == 12
			and pnode.inventory == {"gem": 3}
			and pnode.animation_state == "idle"
			and is_equal_approx(pnode.animation_position, 0.5)
			and pnode.physics_velocity.is_equal_approx(Vector3(0, 1, 0)),
		"T21: set_entity_payload is delivered to the restore hook on activation"
	)
	_check(
		pnode != null
			and _vec3_close(pnode.global_position, Vector3(20, 0, 0))
			and _vec3_close(pnode.rotation, Vector3(0.25, 0.7, -0.1))
			and _vec3_close(pnode.scale, Vector3(1.5, 1.5, 1.5)),
		"T21: restore hook re-applies game-owned pitch/roll/scale while slot owns position/yaw"
	)

	if pnode != null:
		pnode.health = 77
		pnode.inventory = {"gem": 9}
		pnode.animation_state = "run"
		pnode.animation_position = 2.5
		pnode.physics_velocity = Vector3(3, 4, 5)
		pnode.rotation = Vector3(0.4, 0.7, -0.2)
		pnode.scale = Vector3(1.8, 1.8, 1.8)
	sm.debug_set_focus(Vector3(5000, 0, 0))
	sm.debug_force_tick(1.0 / 30.0)
	var captured_a_raw = sm.get_entity_payload(ha21)
	var captured_a: Dictionary = captured_a_raw if captured_a_raw is Dictionary else {}
	var captured_a_velocity: Vector3 = captured_a.get("physics_velocity", Vector3.ZERO)
	var captured_a_scale: Vector3 = captured_a.get("scale", Vector3.ZERO)
	_check(
		captured_a_raw is Dictionary
			and int(captured_a.get("health", -1)) == 77
			and captured_a.get("inventory", {}) == {"gem": 9}
			and captured_a.get("animation_state", "") == "run"
			and is_equal_approx(float(captured_a.get("animation_position", -1.0)), 2.5)
			and captured_a_velocity.is_equal_approx(Vector3(3, 4, 5))
			and is_equal_approx(float(captured_a.get("pitch", -1.0)), 0.4)
			and is_equal_approx(float(captured_a.get("roll", -1.0)), -0.2)
			and captured_a_scale.is_equal_approx(Vector3(1.8, 1.8, 1.8))
			and pnode != null
			and pnode.health == 100,
		"T21: deactivation capture replaces the stored payload and resets the node"
	)

	# Frozen entities with explicit payloads, a probe entity made active again
	# (so save_world() exercises live-node capture), and a plain entity with no
	# payload. Non-data payloads are rejected by set_entity_payload() and never
	# reach the snapshot.
	var hb21 := int(sm.spawn("probe", Vector3(30, 0, 0), -0.4))
	var frozen_payload := {"frozen": true, "value": 7, "list": [1, "x", Vector3(0, 2, 0)]}
	_check(sm.set_entity_payload(hb21, frozen_payload), "T21: frozen probe payload stored")
	_check(sm.set_entity_payload(plain2, api_payload), "T21: plain archetype payload stored")
	var cyclic_payload: Array = []
	cyclic_payload.append(cyclic_payload)
	_check(
		not sm.set_entity_payload(plain2, RefCounted.new())
			and not sm.set_entity_payload(plain2, Callable(self, "_on_activated"))
			and not sm.set_entity_payload(plain2, RID())
			and not sm.set_entity_payload(plain2, {"nested": RefCounted.new()})
			and not sm.set_entity_payload(plain2, [RefCounted.new()])
			and not sm.set_entity_payload(plain2, cyclic_payload)
			and sm.get_entity_payload(plain2) == api_payload,
		"T21: non-data payloads are rejected and leave the stored payload unchanged"
	)
	var hobj := int(sm.spawn("plain", Vector3(4100, 0, 0), 0.0))
	_check(sm.get_entity_payload(hobj) == null, "T21: new entity starts without a payload")

	_captured_node = null
	sm.debug_set_focus(Vector3(20, 0, 0))
	sm.debug_force_tick(1.0 / 30.0)
	_check(
		sm.get_state(ha21).get("state", "") == "active" and _captured_node == pnode,
		"T21: probe entity reactivates from its captured payload"
	)
	if _captured_node != null:
		_captured_node.health = 88

	var payload_save := "user://bubble_lod_test_payload.bin"
	var payload_save2 := "user://bubble_lod_test_payload2.bin"
	var payload_corrupt := "user://bubble_lod_test_payload_corrupt.bin"
	var payload_non_data := "user://bubble_lod_test_payload_non_data.bin"
	var payload_dup := "user://bubble_lod_test_payload_dup.bin"
	_check(sm.save_world(payload_save) == OK, "T21: save_world with payloads returns OK")
	var saved_total := int(sm.debug_stats().get("total", -1))
	var payload_bytes := FileAccess.get_file_as_bytes(payload_save)
	_check(payload_bytes.size() > 24, "T21: payload snapshot has header and body")
	var saved_a_after_raw = sm.get_entity_payload(ha21)
	var saved_a_after: Dictionary = saved_a_after_raw if saved_a_after_raw is Dictionary else {}
	_check(
		int(saved_a_after.get("health", -1)) == 88,
		"T21: save_world captures the active node payload before serializing"
	)
	var info := _snapshot_payload_info(payload_bytes)
	_check(
		int(info.get("payload_count", -1)) == 3
			and int(info.get("end", -1)) == payload_bytes.size(),
		"T21: snapshot stores the three data-only payloads"
	)

	# Craft a valid-checksum snapshot whose last payload record decodes to NIL:
	# load_world() must reject it instead of silently accepting a NIL payload.
	var entries: Array = info.get("entries", [])
	var last_entry: Dictionary = entries[entries.size() - 1] if entries.size() > 0 else {}
	var nil_bytes := var_to_bytes(null)
	var corrupt_full := payload_bytes.slice(0, int(last_entry.get("start", 0)))
	corrupt_full.append_array(_u32_bytes(int(last_entry.get("index", 0))))
	corrupt_full.append_array(_u32_bytes(nil_bytes.size()))
	corrupt_full.append_array(nil_bytes)
	var corrupt_payload := corrupt_full.slice(24)
	corrupt_full.encode_u64(8, corrupt_payload.size())
	corrupt_full.encode_u64(16, _fnv1a(corrupt_payload))
	_write_bytes(payload_corrupt, corrupt_full)
	var still_a_raw = sm.get_entity_payload(ha21)
	var still_a: Dictionary = still_a_raw if still_a_raw is Dictionary else {}
	_check(
		sm.load_world(payload_corrupt) == ERR_FILE_CORRUPT
			and int(sm.debug_stats().get("total", -1)) == saved_total
			and sm.get_state(ha21).get("state", "") == "active"
			and int(still_a.get("health", -1)) == 88,
		"T21: corrupt NIL payload record is rejected before commit"
	)

	# A payload record encoding an Object decodes as EncodedObjectAsID, not the
	# object. load_world() must reject that non-data payload as corrupt too.
	var ref_holder := RefCounted.new()
	var obj_bytes: PackedByteArray = var_to_bytes(ref_holder)
	var non_data_full := payload_bytes.slice(0, int(last_entry.get("start", 0)))
	non_data_full.append_array(_u32_bytes(int(last_entry.get("index", 0))))
	non_data_full.append_array(_u32_bytes(obj_bytes.size()))
	non_data_full.append_array(obj_bytes)
	var non_data_payload := non_data_full.slice(24)
	non_data_full.encode_u64(8, non_data_payload.size())
	non_data_full.encode_u64(16, _fnv1a(non_data_payload))
	_write_bytes(payload_non_data, non_data_full)
	_check(
		sm.load_world(payload_non_data) == ERR_FILE_CORRUPT
			and int(sm.debug_stats().get("total", -1)) == saved_total
			and sm.get_state(ha21).get("state", "") == "active"
			and sm.get_entity_payload(ha21) == saved_a_after_raw,
		"T21: object-encoded payload record is rejected before commit"
	)

	# Craft a valid-checksum snapshot with duplicate payload records for one
	# slot: SimState validation must reject it before commit as well.
	var dup_payload := payload_bytes.slice(24)
	dup_payload.append_array(payload_bytes.slice(int(last_entry.get("start", 0)) - 24))
	if entries.size() > 0:
		dup_payload.encode_u32(
			int(info.get("payload_count_pos", 0)) - 24,
			int(info.get("payload_count", 0)) + 1
		)
	var dup_full := payload_bytes.slice(0, 24)
	dup_full.append_array(dup_payload)
	dup_full.encode_u64(8, dup_payload.size())
	dup_full.encode_u64(16, _fnv1a(dup_payload))
	_write_bytes(payload_dup, dup_full)
	_check(
		sm.load_world(payload_dup) == ERR_FILE_CORRUPT
			and int(sm.debug_stats().get("total", -1)) == saved_total
			and sm.get_state(ha21).get("state", "") == "active",
		"T21: duplicate payload slot records are rejected before commit"
	)

	# Mutate the live world before loading: despawn hobj and spawn an extra
	# entity; the valid snapshot must restore hobj and drop the extra entity.
	_check(sm.despawn(hobj), "T21: post-save despawn succeeds")
	var extra := int(sm.spawn("plain", Vector3(9999, 0, 0), 0.0))
	_check(extra != 0, "T21: post-save spawn succeeds")
	_check(sm.load_world(payload_save) == OK, "T21: load_world restores the payload snapshot")
	_check(
		int(sm.debug_stats().get("total", -1)) == saved_total
			and not sm.get_state(hobj).is_empty()
			and sm.get_state(ha21).get("state", "") == "frozen"
			and sm.get_state(extra).is_empty(),
		"T21: load restores the saved world and drops post-save entities"
	)
	var loaded_a_raw = sm.get_entity_payload(ha21)
	var loaded_a: Dictionary = loaded_a_raw if loaded_a_raw is Dictionary else {}
	var loaded_hb_raw = sm.get_entity_payload(hb21)
	var loaded_hb: Dictionary = loaded_hb_raw if loaded_hb_raw is Dictionary else {}
	var hb_list: Array = loaded_hb.get("list", [])
	var hb_list_vec: Vector3 = hb_list[2] if hb_list.size() > 2 else Vector3.ZERO
	var loaded_plain_raw = sm.get_entity_payload(plain2)
	var loaded_plain: Dictionary = loaded_plain_raw if loaded_plain_raw is Dictionary else {}
	var loaded_plain_tags: Array = loaded_plain.get("tags", [])
	var loaded_plain_vec: Vector3 = loaded_plain.get("v", Vector3.ZERO)
	var loaded_plain_nested: Dictionary = loaded_plain.get("nested", {})
	_check(
		loaded_a_raw is Dictionary
			and int(loaded_a.get("health", -1)) == 88
			and int(loaded_a.get("animation_position", -1.0) * 10.0) == 25
			and loaded_hb_raw is Dictionary
			and loaded_hb.get("frozen", false) == true
			and int(loaded_hb.get("value", -1)) == 7
			and hb_list.size() == 3
			and int(hb_list[0]) == 1
			and String(hb_list[1]) == "x"
			and hb_list_vec.is_equal_approx(Vector3(0, 2, 0))
			and loaded_plain_raw is Dictionary
			and int(loaded_plain.get("hp", -1)) == 5
			and loaded_plain_tags.size() == 2
			and String(loaded_plain_tags[0]) == "a"
			and String(loaded_plain_tags[1]) == "b"
			and loaded_plain_vec.is_equal_approx(Vector3(1, 2, 3))
			and loaded_plain_nested.get("ok", false) == true
			and sm.get_entity_payload(hobj) == null,
		"T21: load restores captured, explicit, and no-hook payloads"
	)
	_check(sm.save_world(payload_save2) == OK, "T21: second save with payloads returns OK")
	_check(
		FileAccess.get_file_as_bytes(payload_save2) == payload_bytes,
		"T21: payload save -> load -> save is byte-identical"
	)

	_captured_node = null
	sm.debug_set_focus(Vector3(20, 0, 0))
	sm.debug_force_tick(1.0 / 30.0)
	var reloaded_node: Variant = _captured_node
	_check(
		reloaded_node != null
			and sm.get_state(ha21).get("state", "") == "active"
			and reloaded_node.health == 88
			and reloaded_node.animation_state == "run"
			and reloaded_node.inventory == {"gem": 9}
			and is_equal_approx(reloaded_node.animation_position, 2.5)
			and reloaded_node.physics_velocity.is_equal_approx(Vector3(3, 4, 5))
			and _vec3_close(reloaded_node.global_position, Vector3(20, 0, 0))
			and _vec3_close(reloaded_node.rotation, Vector3(0.4, 0.7, -0.2))
			and _vec3_close(reloaded_node.scale, Vector3(1.8, 1.8, 1.8)),
		"T21: post-load activation restores the saved payload through the hook"
	)

	# T21b: version 1 snapshots (no payload section) remain loadable and
	# reserialize to the same version 2 bytes when there are no payloads.
	var v1m := BubbleLODManager.new()
	root.add_child(v1m)
	v1m.activate_radius = 150.0
	v1m.deactivate_radius = 180.0
	v1m.spawn_budget_per_frame = 4
	v1m.far_visual_radius = 0.0
	v1m.register_archetype("plain", load("res://Wanderer.tscn") as PackedScene, 1)
	var vh := int(v1m.spawn("plain", Vector3(5, 0, 0), 0.2))
	var v2_path := "user://bubble_lod_test_v2.bin"
	var v1_path := "user://bubble_lod_test_v1.bin"
	var v2_path_b := "user://bubble_lod_test_v2b.bin"
	_check(v1m.save_world(v2_path) == OK, "T21b: v2 baseline save returns OK")
	var v2_bytes := FileAccess.get_file_as_bytes(v2_path)
	_check(
		v2_bytes.decode_u32(4) == 2
			and v2_bytes.slice(v2_bytes.size() - 4).decode_u32(0) == 0,
		"T21b: v2 snapshot carries an empty payload count tail"
	)
	var v1_bytes := v2_bytes.slice(0, v2_bytes.size() - 4)
	var v1_payload := v1_bytes.slice(24)
	v1_bytes.encode_u32(4, 1)
	v1_bytes.encode_u64(8, v1_payload.size())
	v1_bytes.encode_u64(16, _fnv1a(v1_payload))
	_write_bytes(v1_path, v1_bytes)
	_check(v1m.despawn(vh), "T21b: despawn before v1 load")
	_check(
		v1m.load_world(v1_path) == OK
			and not v1m.get_state(vh).is_empty()
			and v1m.get_state(vh).get("state", "") == "frozen"
			and v1m.get_entity_payload(vh) == null,
		"T21b: version 1 snapshot loads with an empty payload map"
	)
	_check(v1m.save_world(v2_path_b) == OK, "T21b: save after v1 load returns OK")
	_check(
		FileAccess.get_file_as_bytes(v2_path_b) == v2_bytes,
		"T21b: v1-loaded world reserializes byte-identically to the v2 baseline"
	)

	for path in [
		payload_save,
		payload_save2,
		payload_corrupt,
		payload_non_data,
		payload_dup,
		v2_path,
		v1_path,
		v2_path_b,
	]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	sm.free()
	v1m.free()

	# T22: archetype re-registration rules (P0-2). A registered archetype scene
	# is immutable. Re-registering the same PackedScene resource is an
	# idempotent no-op (pool_size ignored); a different scene under an existing
	# name is rejected with pools, active nodes, and far visuals untouched.
	var am := BubbleLODManager.new()
	root.add_child(am)
	am.activate_radius = 150.0
	am.deactivate_radius = 180.0
	am.spawn_budget_per_frame = 4
	am.far_visual_radius = 450.0
	am.pool_allow_grow = false
	var scene_a := load("res://Wanderer.tscn") as PackedScene
	var scene_a_probe := scene_a.instantiate() as MeshInstance3D
	var scene_a_mesh: Mesh = scene_a_probe.mesh if scene_a_probe != null else null
	if scene_a_probe != null:
		scene_a_probe.free()
	am.register_archetype("slot_a", scene_a, 2)
	am.connect("entity_activated", Callable(self, "_on_activated"))
	_captured_node = null
	var a_active := int(am.spawn("slot_a", Vector3(15, 0, 0), 0.0))
	var a_far := int(am.spawn("slot_a", Vector3(300, 0, 0), 0.0))
	am.debug_set_focus(Vector3(15, 0, 0))
	am.debug_force_tick(1.0 / 30.0)
	var active_node_a: Variant = _captured_node
	var stats_a := am.debug_stats()
	_check(
		active_node_a != null
			and am.get_state(a_active).get("state", "") == "active"
			and _pool_free(am, &"slot_a") == 1
			and int(stats_a.get("far_visual", -1)) == 1,
		"T22: baseline archetype has one active node, one parked node, and one far visual"
	)
	_check(
		active_node_a != null and active_node_a.get_script() == null,
		"T22: active node is an instance of scene A"
	)
	var active_instance_id: int = active_node_a.get_instance_id() if active_node_a != null else 0

	# Different scene under the same name must be rejected.
	am.register_archetype("slot_a", probe_scene, 2)
	var stats_after_reject := am.debug_stats()
	_check(
		int(stats_after_reject.get("total", -1)) == 2
			and int(stats_after_reject.get("active", -1)) == 1
			and _pool_free(am, &"slot_a") == 1
			and am.get_state(a_active).get("state", "") == "active"
			and active_node_a != null
			and is_instance_valid(active_node_a)
			and active_node_a.get_instance_id() == active_instance_id
			and am.get_state(a_far).get("state", "") == "frozen",
		"T22: different-scene re-registration is rejected with pool and active node intact"
	)

	# A tick keeps the far visual on the original scene A mesh and does not
	# rebuild or append pools.
	am.debug_force_tick(1.0 / 30.0)
	var far_visual_node := am.get_node_or_null("FarVisual_slot_a") as MultiMeshInstance3D
	_check(
		int(am.debug_stats().get("far_visual", -1)) == 1
			and _pool_free(am, &"slot_a") == 1
			and active_node_a != null
			and active_node_a.get_instance_id() == active_instance_id
			and far_visual_node != null
			and far_visual_node.multimesh != null
			and far_visual_node.multimesh.mesh == scene_a_mesh,
		"T22: far visuals and active node survive the rejected replacement tick"
	)

	# New activations after rejection still come from scene A's remaining node.
	_captured_node = null
	var a_new := int(am.spawn("slot_a", Vector3(20, 0, 0), 0.0))
	am.debug_force_tick(1.0 / 30.0)
	var active_node_new: Variant = _captured_node
	_check(
		active_node_new != null
			and active_node_new != active_node_a
			and active_node_new.get_script() == null
			and not active_node_new.has_method("_bubble_lod_capture_state")
			and am.get_state(a_new).get("state", "") == "active"
			and _pool_free(am, &"slot_a") == 0,
		"T22: activations after rejection still use scene A nodes only"
	)

	# Same PackedScene resource re-register is an explicit no-op; pool_size is
	# ignored and active/pooled state is untouched.
	var active_node_new_id: int = active_node_new.get_instance_id() if active_node_new != null else 0
	am.register_archetype("slot_a", scene_a, 5)
	_check(
		int(am.debug_stats().get("total", -1)) == 3
			and int(am.debug_stats().get("active", -1)) == 2
			and _pool_free(am, &"slot_a") == 0
			and active_node_a != null
			and active_node_a.get_instance_id() == active_instance_id
			and active_node_new != null
			and active_node_new.get_instance_id() == active_node_new_id
			and am.get_state(a_active).get("state", "") == "active"
			and am.get_state(a_new).get("state", "") == "active",
		"T22: same-scene re-registration is an idempotent no-op that ignores pool_size"
	)
	am.free()

	# T23: far-visual fidelity and mesh-extent bounds (P1-1/P1-2). Every
	# visible static MeshInstance3D becomes a layer with its accumulated
	# relative transform and baked surface materials; hidden meshes are
	# skipped. Bounds are derived from each mesh's transformed AABB rather
	# than a fixed 2 m margin around root positions.
	var far_scene_nested := FarCases.make_nested_transform_scene()
	var far_scene_multi := FarCases.make_multi_mesh_scene()
	var far_scene_bounds := FarCases.make_large_offset_scene()
	var vm := BubbleLODManager.new()
	root.add_child(vm)
	vm.activate_radius = 150.0
	vm.deactivate_radius = 180.0
	vm.spawn_budget_per_frame = 16
	vm.far_visual_radius = 450.0
	vm.pool_allow_grow = false
	vm.register_archetype("nested", far_scene_nested, 1)
	vm.register_archetype("multi", far_scene_multi, 1)
	vm.register_archetype("bounds", far_scene_bounds, 2)
	vm.connect("entity_activated", Callable(self, "_on_activated"))

	# Nested offset group + rotated/scaled leaf + per-surface override:
	# the far mesh must be a private baked copy with both active materials.
	_activated_nodes.clear()
	_captured_node = null
	var vn := int(vm.spawn("nested", Vector3(10, 0, 0), 0.7))
	vm.debug_set_focus(Vector3(10, 0, 0))
	vm.debug_force_tick(1.0 / 30.0)
	var nested_active: Variant = _captured_node
	var nested_expected_corners: Array = []
	var nested_runtime_mesh: Mesh = null
	var nested_runtime_mat0: Material = null
	var nested_runtime_mat1: Material = null
	if nested_active != null:
		var nested_active_mesh := nested_active.get_node("OffsetGroup/Surfaces") as MeshInstance3D
		nested_runtime_mesh = nested_active_mesh.mesh
		nested_runtime_mat0 = nested_active_mesh.get_active_material(0)
		nested_runtime_mat1 = nested_active_mesh.get_active_material(1)
		for corner in FarCases.aabb_corners(nested_runtime_mesh.get_aabb()):
			nested_expected_corners.append(nested_active_mesh.global_transform * corner)
	_check(
		vn != 0 and nested_active != null and vm.get_state(vn).get("state", "") == "active",
		"T23: nested-transform entity activates"
	)
	vm.debug_set_focus(Vector3(310, 0, 0))
	vm.debug_force_tick(1.0 / 30.0)
	var nested_far := vm.get_node_or_null("FarVisual_nested") as MultiMeshInstance3D
	var nested_far_mesh: Mesh = nested_far.multimesh.mesh if nested_far != null and nested_far.multimesh != null else null
	_check(
		nested_far != null
			and vm.get_state(vn).get("state", "") == "frozen"
			and int(vm.debug_stats().get("far_visual", -1)) == 1,
		"T23: nested entity appears in one far-visual layer"
	)
	_check(
		nested_far != null
			and nested_far.material_override == null
			and nested_far_mesh != null
			and nested_runtime_mesh != null
			and nested_far_mesh != nested_runtime_mesh
			and nested_far_mesh.surface_get_material(0) == nested_runtime_mat0
			and nested_far_mesh.surface_get_material(1) == nested_runtime_mat1
			and nested_runtime_mesh.surface_get_material(1) != nested_runtime_mat1,
		"T23: per-surface overrides bake a private multi-surface far mesh"
	)
	var nested_far_aabb: AABB = AABB()
	if nested_far != null and nested_far.multimesh != null:
		nested_far_aabb = nested_far.multimesh.get_custom_aabb()
	var nested_bounds_ok := nested_expected_corners.size() == 8
	for point in nested_expected_corners:
		if not _point_in_aabb(nested_far_aabb, point, 0.05):
			nested_bounds_ok = false
	_check(
		nested_bounds_ok and nested_far_aabb.position.y > 2.0,
		"T23: far bounds enclose the transformed nested mesh extents"
	)

	# Multiple visible mesh children -> one layer per mesh; hidden mesh skipped.
	_activated_nodes.clear()
	_captured_node = null
	var vmulti := int(vm.spawn("multi", Vector3(1000, 0, 0), -0.4))
	vm.debug_set_focus(Vector3(1000, 0, 0))
	vm.debug_force_tick(1.0 / 30.0)
	var multi_active: Variant = _captured_node
	var multi_expected: Array = []
	var multi_sphere_mesh: Mesh = null
	var multi_sphere_override: Material = null
	var multi_surfaces_mesh: Mesh = null
	var multi_surface_mat0: Material = null
	var multi_surface_mat1: Material = null
	if multi_active != null:
		var multi_active_meshes: Array = FarCases.visible_mesh_instances(multi_active)
		if multi_active_meshes.size() == 2:
			var multi_sphere := multi_active_meshes[0] as MeshInstance3D
			var multi_surfaces := multi_active_meshes[1] as MeshInstance3D
			multi_sphere_mesh = multi_sphere.mesh
			multi_sphere_override = multi_sphere.get_active_material(0)
			multi_surfaces_mesh = multi_surfaces.mesh
			multi_surface_mat0 = multi_surfaces_mesh.surface_get_material(0)
			multi_surface_mat1 = multi_surfaces_mesh.surface_get_material(1)
			for node in multi_active_meshes:
				var mesh_instance := node as MeshInstance3D
				var corners: Array = []
				for corner in FarCases.aabb_corners(mesh_instance.mesh.get_aabb()):
					corners.append(mesh_instance.global_transform * corner)
				multi_expected.append(corners)
	vm.debug_set_focus(Vector3(1300, 0, 0))
	vm.debug_force_tick(1.0 / 30.0)
	var multi_far_1 := vm.get_node_or_null("FarVisual_multi") as MultiMeshInstance3D
	var multi_far_2 := vm.get_node_or_null("FarVisual_multi_2") as MultiMeshInstance3D
	var multi_far_3 := vm.get_node_or_null("FarVisual_multi_3") as MultiMeshInstance3D
	_check(
		vmulti != 0 and multi_active != null
			and multi_far_1 != null and multi_far_2 != null and multi_far_3 == null
			and vm.get_state(vmulti).get("state", "") == "frozen"
			and int(vm.debug_stats().get("far_visual", -1)) == 1,
		"T23: two visible mesh children create two far layers and skip the hidden mesh"
	)
	var multi_far_1_mesh: Mesh = multi_far_1.multimesh.mesh if multi_far_1 != null and multi_far_1.multimesh != null else null
	var multi_far_2_mesh: Mesh = multi_far_2.multimesh.mesh if multi_far_2 != null and multi_far_2.multimesh != null else null
	_check(
		multi_far_1_mesh == multi_sphere_mesh
			and multi_far_1.material_override == multi_sphere_override
			and multi_far_2_mesh == multi_surfaces_mesh
			and multi_far_2.material_override == null
			and multi_surfaces_mesh.surface_get_material(0) == multi_surface_mat0
			and multi_surfaces_mesh.surface_get_material(1) == multi_surface_mat1,
		"T23: single override reuses the source mesh; embedded multi-surface materials stay intact"
	)
	var multi_bounds_ok := multi_far_1 != null and multi_far_2 != null and multi_expected.size() == 2
	if multi_bounds_ok:
		var far_aabb_1: AABB = multi_far_1.multimesh.get_custom_aabb()
		var far_aabb_2: AABB = multi_far_2.multimesh.get_custom_aabb()
		for point in multi_expected[0]:
			if not _point_in_aabb(far_aabb_1, point, 0.05):
				multi_bounds_ok = false
		for point in multi_expected[1]:
			if not _point_in_aabb(far_aabb_2, point, 0.05):
				multi_bounds_ok = false
	_check(multi_bounds_ok, "T23: each mesh layer's far bounds enclose its transformed mesh extents")

	# Large offset + large scale mesh on two entities: old fixed 2 m bounds
	# around root positions would miss the geometry entirely.
	_activated_nodes.clear()
	_captured_node = null
	var vb1 := int(vm.spawn("bounds", Vector3(3000, 0, 0), 0.2))
	var vb2 := int(vm.spawn("bounds", Vector3(3010, 0, 5), -0.8))
	vm.debug_set_focus(Vector3(3005, 0, 2.5))
	vm.debug_force_tick(1.0 / 30.0)
	var bounds_expected: Array = []
	for index in _activated_nodes.keys():
		var bounds_active := _activated_nodes[index] as Node3D
		for node in FarCases.visible_mesh_instances(bounds_active):
			var mesh_instance := node as MeshInstance3D
			for corner in FarCases.aabb_corners(mesh_instance.mesh.get_aabb()):
				bounds_expected.append(mesh_instance.global_transform * corner)
	_check(
		vb1 != 0 and vb2 != 0
			and vm.get_state(vb1).get("state", "") == "active"
			and vm.get_state(vb2).get("state", "") == "active"
			and bounds_expected.size() == 16,
		"T23: bounds entities activate with two pooled nodes"
	)
	vm.debug_set_focus(Vector3(3305, 0, 2.5))
	vm.debug_force_tick(1.0 / 30.0)
	var large_far := vm.get_node_or_null("FarVisual_bounds") as MultiMeshInstance3D
	var large_far_aabb: AABB = AABB()
	if large_far != null and large_far.multimesh != null:
		large_far_aabb = large_far.multimesh.get_custom_aabb()
	var large_bounds_ok := large_far != null and bounds_expected.size() == 16
	for point in bounds_expected:
		if not _point_in_aabb(large_far_aabb, point, 0.05):
			large_bounds_ok = false
	_check(
		large_bounds_ok and large_far_aabb.position.y > 2.0
			and vm.get_state(vb1).get("state", "") == "frozen"
			and vm.get_state(vb2).get("state", "") == "frozen"
			and int(vm.debug_stats().get("far_visual", -1)) == 2,
		"T23: large offset mesh extents drive far bounds for two far entities"
	)
	vm.free()

	# T24: external deletion of manager-owned helper nodes must not leave
	# dangling raw pointers. A freed far layer is rebuilt on the next far
	# update; a freed PoolRoot is recreated when an active node is parked.
	var fm_far := BubbleLODManager.new()
	root.add_child(fm_far)
	fm_far.activate_radius = 150.0
	fm_far.deactivate_radius = 180.0
	fm_far.spawn_budget_per_frame = 4
	fm_far.far_visual_radius = 450.0
	fm_far.pool_allow_grow = false
	fm_far.register_archetype("far_ext", load("res://Wanderer.tscn") as PackedScene, 1)
	var far_ext_handle := int(fm_far.spawn("far_ext", Vector3(300, 0, 0), 0.0))
	fm_far.debug_set_focus(Vector3.ZERO)
	fm_far.debug_force_tick(1.0 / 30.0)
	var first_far_node := fm_far.get_node_or_null("FarVisual_far_ext") as MultiMeshInstance3D
	var first_far_id: int = first_far_node.get_instance_id() if first_far_node != null else 0
	_check(
		far_ext_handle != 0 and first_far_node != null
			and int(fm_far.debug_stats().get("far_visual", -1)) == 1,
		"T24: far layer exists before external deletion"
	)
	if first_far_node != null:
		first_far_node.free()
	_check(fm_far.get_node_or_null("FarVisual_far_ext") == null, "T24: far layer was externally freed")
	fm_far.debug_force_tick(1.0 / 30.0)
	var rebuilt_far_node := fm_far.get_node_or_null("FarVisual_far_ext") as MultiMeshInstance3D
	_check(
		rebuilt_far_node != null and rebuilt_far_node.get_instance_id() != first_far_id
			and int(fm_far.debug_stats().get("far_visual", -1)) == 1,
		"T24: far layer is rebuilt after external deletion"
	)
	var rebuilt_far_id: int = rebuilt_far_node.get_instance_id() if rebuilt_far_node != null else 0
	if rebuilt_far_node != null:
		rebuilt_far_node.free()
	fm_far.far_visual_radius = 0.0
	_check(
		rebuilt_far_id != 0 and fm_far.get_node_or_null("FarVisual_far_ext") == null
			and int(fm_far.debug_stats().get("far_visual", -1)) == 0,
		"T24: disabling the far radius after external deletion is safe"
	)
	fm_far.free()

	var fm_pool := BubbleLODManager.new()
	root.add_child(fm_pool)
	fm_pool.activate_radius = 150.0
	fm_pool.deactivate_radius = 180.0
	fm_pool.spawn_budget_per_frame = 4
	fm_pool.far_visual_radius = 0.0
	fm_pool.pool_allow_grow = false
	fm_pool.register_archetype("root_ext", load("res://Wanderer.tscn") as PackedScene, 2)
	fm_pool.connect("entity_activated", Callable(self, "_on_activated"))
	_captured_node = null
	var root_ext_handle := int(fm_pool.spawn("root_ext", Vector3.ZERO, 0.0))
	fm_pool.debug_set_focus(Vector3.ZERO)
	fm_pool.debug_force_tick(1.0 / 30.0)
	var first_pool_root := fm_pool.get_node_or_null("PoolRoot")
	var root_ext_node: Variant = _captured_node
	_check(
		root_ext_handle != 0 and first_pool_root != null and root_ext_node != null
			and _pool_free(fm_pool, &"root_ext") == 1,
		"T24: pool root and parked node exist before external deletion"
	)
	if first_pool_root != null:
		first_pool_root.free()
	_check(fm_pool.get_node_or_null("PoolRoot") == null, "T24: pool root was externally freed")
	_check(fm_pool.despawn(root_ext_handle), "T24: despawn after external PoolRoot deletion succeeds")
	_check(fm_pool.get_node_or_null("PoolRoot") != null, "T24: manager recreates PoolRoot after external deletion")
	_captured_node = null
	var root_ext_handle2 := int(fm_pool.spawn("root_ext", Vector3.ZERO, 0.25))
	fm_pool.debug_force_tick(1.0 / 30.0)
	_check(
		root_ext_handle2 != root_ext_handle
			and fm_pool.get_state(root_ext_handle2).get("state", "") == "active"
			and _captured_node == root_ext_node,
		"T24: recycled active entity activates on a parked node after PoolRoot recreation"
	)
	fm_pool.free()

	# T25: non-uniform baseline scale combined with gameplay-modified pitch/
	# roll and per-entity scale. Slot yaw stays 0.7 across deactivation and
	# reactivation while the hook restores the entity's own rotation/scale.
	var yaw_mgr := BubbleLODManager.new()
	root.add_child(yaw_mgr)
	yaw_mgr.activate_radius = 150.0
	yaw_mgr.deactivate_radius = 180.0
	yaw_mgr.spawn_budget_per_frame = 4
	yaw_mgr.far_visual_radius = 0.0
	yaw_mgr.pool_allow_grow = false
	yaw_mgr.register_archetype("yaw_probe", load("res://test/lifecycle_probe.tscn") as PackedScene, 1)
	yaw_mgr.connect("entity_activated", Callable(self, "_on_activated"))
	_captured_node = null
	var yaw_handle := int(yaw_mgr.spawn("yaw_probe", Vector3(20, 0, 0), 0.7))
	yaw_mgr.debug_set_focus(Vector3(20, 0, 0))
	yaw_mgr.debug_force_tick(1.0 / 30.0)
	var yaw_node_a: Variant = _captured_node
	var initial_yaw := 0.0
	if yaw_node_a != null:
		initial_yaw = float(yaw_node_a.rotation.y)
		yaw_node_a.rotation.x = 0.9
		yaw_node_a.rotation.z = -0.4
		yaw_node_a.scale = Vector3(1.5, 0.9, 2.0)
	_check(
		yaw_handle != 0 and yaw_node_a != null and absf(initial_yaw - 0.7) < 0.001
			and _vec3_close(yaw_node_a.rotation, Vector3(0.9, 0.7, -0.4)),
		"T25: gameplay pitch/roll modification keeps slot yaw on a non-uniform baseline"
	)
	yaw_mgr.debug_set_focus(Vector3(1020, 0, 0))
	yaw_mgr.debug_force_tick(1.0 / 30.0)
	_captured_node = null
	yaw_mgr.debug_set_focus(Vector3(20, 0, 0))
	yaw_mgr.debug_force_tick(1.0 / 30.0)
	var yaw_node_b: Variant = _captured_node
	_check(
		yaw_node_a != null and yaw_node_b != null and yaw_node_b == yaw_node_a
			and _vec3_close(yaw_node_b.rotation, Vector3(0.9, 0.7, -0.4))
			and _vec3_close(yaw_node_b.scale, Vector3(1.5, 0.9, 2.0)),
		"T25: reactivation restores pitch/roll/scale while preserving slot yaw"
	)
	yaw_mgr.free()

	# T26: optional stage profiling. Disabled by default with zeroed values;
	# enabling exposes per-stage timings for the latest tick and far counts.
	var prof_mgr := BubbleLODManager.new()
	root.add_child(prof_mgr)
	prof_mgr.activate_radius = 150.0
	prof_mgr.deactivate_radius = 180.0
	prof_mgr.spawn_budget_per_frame = 4
	prof_mgr.far_visual_radius = 450.0
	prof_mgr.pool_allow_grow = false
	prof_mgr.register_archetype("prof", load("res://Wanderer.tscn") as PackedScene, 2)
	var default_profile: Dictionary = prof_mgr.get_stage_profile()
	_check(
		default_profile.get("enabled", true) == false
			and float(default_profile.get("total_ms", -1.0)) == 0.0
			and float(default_profile.get("far_collect_ms", -1.0)) == 0.0
			and int(default_profile.get("far_layers", -1)) == 0,
		"T26: stage profiling is disabled and zeroed by default"
	)
	var prof_active_handle := int(prof_mgr.spawn("prof", Vector3(10, 0, 0), 0.0))
	var prof_far_handle := int(prof_mgr.spawn("prof", Vector3(300, 0, 0), 0.0))
	prof_mgr.set_profiling_enabled(true)
	prof_mgr.debug_set_focus(Vector3.ZERO)
	prof_mgr.debug_force_tick(1.0 / 30.0)
	var profile: Dictionary = prof_mgr.get_stage_profile()
	var profile_keys := [
		"total_ms", "integration_ms", "activation_scan_ms", "activation_sort_ms",
		"node_acquire_ms", "activation_ms", "deactivation_ms", "far_collect_ms",
		"far_transform_bounds_ms", "far_upload_ms",
		"far_reset_ms", "far_archetype_resolve_ms", "far_slot_collect_ms",
		"far_layer_prepare_ms", "far_transform_ms", "far_buffer_populate_ms",
		"far_bounds_ms", "far_buffer_grow_ms", "far_visible_count_ms",
		"far_buffer_upload_ms", "far_aabb_update_ms", "far_visibility_ms",
	]
	var profile_nonnegative := true
	for key in profile_keys:
		if not profile.has(key) or float(profile[key]) < 0.0:
			profile_nonnegative = false
	_check(
		profile.get("enabled", false) == true and profile_nonnegative
			and float(profile.get("total_ms", 0.0)) > 0.0
			and int(profile.get("slots_scanned", -1)) >= 2
			and int(profile.get("frozen_slots_scanned", -1)) == 1
			and int(profile.get("far_entities", -1)) == 1
			and int(profile.get("dirty_entities", -1)) == 1
			and int(profile.get("far_layers", -1)) == 1
			and int(profile.get("far_layers_total", -1)) == 1
			and int(profile.get("transforms_written", -1)) == 1
			and int(profile.get("multi_mesh_uploads", -1)) == 1
			and int(profile.get("aabb_updates", -1)) == 1
			and int(profile.get("buffer_reallocations", -1)) == 1
			and int(profile.get("buffer_capacity", -1)) == 1
			and int(profile.get("buffer_upload_bytes", -1)) == 48
			and int(profile.get("visibility_writes", -1)) == 2
			and int(profile.get("visibility_changes", -1)) == 2
			and prof_active_handle != 0 and prof_far_handle != 0
			and prof_mgr.get_state(prof_active_handle).get("state", "") == "active"
			and prof_mgr.get_state(prof_far_handle).get("state", "") == "frozen",
		"T26: enabled stage profile reports the latest tick and detailed far work counters"
	)
	prof_mgr.debug_force_tick(1.0 / 30.0)
	var unchanged_profile: Dictionary = prof_mgr.get_stage_profile()
	_check(
		int(unchanged_profile.get("slots_scanned", -1)) == 0
			and int(unchanged_profile.get("frozen_slots_scanned", -1)) == 0
			and int(unchanged_profile.get("far_entities", -1)) == 1
			and int(unchanged_profile.get("dirty_entities", -1)) == 0
			and int(unchanged_profile.get("far_layers", -1)) == 0
			and int(unchanged_profile.get("far_layers_total", -1)) == 1
			and int(unchanged_profile.get("transforms_written", -1)) == 0
			and int(unchanged_profile.get("multi_mesh_uploads", -1)) == 0
			and int(unchanged_profile.get("aabb_updates", -1)) == 0
			and int(unchanged_profile.get("buffer_reallocations", -1)) == 0
			and int(unchanged_profile.get("buffer_capacity", -1)) == 0
			and int(unchanged_profile.get("buffer_upload_bytes", -1)) == 0
			and int(unchanged_profile.get("visibility_writes", -1)) == 0
			and int(unchanged_profile.get("visibility_changes", -1)) == 0,
		"T26: unchanged clean tick performs no far transform/upload/AABB/visibility work"
	)
	var prof_far_node := prof_mgr.get_node_or_null("FarVisual_prof") as MultiMeshInstance3D
	var prof_mm: MultiMesh = prof_far_node.multimesh if prof_far_node != null else null
	var prof_buffer: PackedFloat32Array = prof_mm.get_buffer() if prof_mm != null else PackedFloat32Array()
	var prof_aabb: AABB = prof_mm.get_custom_aabb() if prof_mm != null else AABB()
	var prof_visible_count: int = prof_mm.visible_instance_count if prof_mm != null else -1
	var prof_node_visible: bool = prof_far_node.visible if prof_far_node != null else false
	prof_mgr.set_profiling_enabled(false)
	var cleared_profile: Dictionary = prof_mgr.get_stage_profile()
	_check(
		cleared_profile.get("enabled", true) == false
			and float(cleared_profile.get("total_ms", -1.0)) == 0.0
			and float(cleared_profile.get("far_transform_ms", -1.0)) == 0.0
			and int(cleared_profile.get("far_layers", -1)) == 0
			and int(cleared_profile.get("far_layers_total", -1)) == 0
			and int(cleared_profile.get("transforms_written", -1)) == 0
			and int(cleared_profile.get("multi_mesh_uploads", -1)) == 0,
		"T26: disabling stage profiling clears the recorded values"
	)
	prof_mgr.debug_force_tick(1.0 / 30.0)
	var disabled_far_node := prof_mgr.get_node_or_null("FarVisual_prof") as MultiMeshInstance3D
	var disabled_mm: MultiMesh = disabled_far_node.multimesh if disabled_far_node != null else null
	var disabled_profile: Dictionary = prof_mgr.get_stage_profile()
	_check(
		prof_mm != null and disabled_mm != null
			and disabled_mm.get_buffer() == prof_buffer
			and disabled_mm.get_custom_aabb() == prof_aabb
			and disabled_mm.visible_instance_count == prof_visible_count
			and disabled_far_node.visible == prof_node_visible
			and disabled_profile.get("enabled", true) == false
			and float(disabled_profile.get("total_ms", -1.0)) == 0.0
			and float(disabled_profile.get("far_transform_ms", -1.0)) == 0.0,
		"T26: disabled profiling path emits identical far data and stays zeroed"
	)
	prof_mgr.free()

	# T26b: more than one profiling chunk (300 > 256) and non-power-of-two
	# far count inside a 512-capacity buffer.
	var prof_many := BubbleLODManager.new()
	root.add_child(prof_many)
	prof_many.activate_radius = 150.0
	prof_many.deactivate_radius = 180.0
	prof_many.spawn_budget_per_frame = 4
	prof_many.far_visual_radius = 450.0
	prof_many.pool_allow_grow = false
	prof_many.register_archetype("prof_many", load("res://Wanderer.tscn") as PackedScene, 0)
	var prof_many_handles: Array = []
	for i in 300:
		prof_many_handles.append(int(prof_many.spawn("prof_many", Vector3(200.0 + float(i) * 0.5, 0.0, 0.0), 0.0)))
	prof_many.debug_set_focus(Vector3.ZERO)
	prof_many.set_profiling_enabled(true)
	prof_many.debug_force_tick(1.0 / 30.0)
	var many_profile: Dictionary = prof_many.get_stage_profile()
	var many_far := prof_many.get_node_or_null("FarVisual_prof_many") as MultiMeshInstance3D
	var many_mm: MultiMesh = many_far.multimesh if many_far != null else null
	_check(
		int(many_profile.get("slots_scanned", -1)) == 512
			and int(many_profile.get("frozen_slots_scanned", -1)) == 300
			and int(many_profile.get("far_entities", -1)) == 300
			and int(many_profile.get("dirty_entities", -1)) == 300
			and int(many_profile.get("far_layers", -1)) == 1
			and int(many_profile.get("transforms_written", -1)) == 300
			and int(many_profile.get("multi_mesh_uploads", -1)) == 1
			and int(many_profile.get("aabb_updates", -1)) == 1
			and int(many_profile.get("buffer_reallocations", -1)) == 1
			and int(many_profile.get("buffer_capacity", -1)) == 512
			and int(many_profile.get("buffer_upload_bytes", -1)) == 512 * 12 * 4
			and many_mm != null and many_mm.instance_count == 512
			and many_mm.visible_instance_count == 300,
		"T26: profiling split handles multiple chunks and capacity padding"
	)
	prof_many.set_entity_velocity(int(prof_many_handles[0]), Vector3(0.0, 0.0, 3.0))
	prof_many.debug_force_tick(1.0 / 30.0)
	var many_sparse_profile: Dictionary = prof_many.get_stage_profile()
	_check(
		int(many_sparse_profile.get("slots_scanned", -1)) == 0
			and int(many_sparse_profile.get("frozen_slots_scanned", -1)) == 1
			and int(many_sparse_profile.get("far_entities", -1)) == 300
			and int(many_sparse_profile.get("dirty_entities", -1)) == 1
			and int(many_sparse_profile.get("far_layers", -1)) == 1
			and int(many_sparse_profile.get("transforms_written", -1)) == 1
			and int(many_sparse_profile.get("multi_mesh_uploads", -1)) == 1
			and int(many_sparse_profile.get("buffer_capacity", -1)) == 512
			and int(many_sparse_profile.get("buffer_upload_bytes", -1)) == 512 * 12 * 4
			and int(many_sparse_profile.get("buffer_reallocations", -1)) == 0,
		"T26: sparse moving member uses incremental dirty update without full scan"
	)
	for handle in prof_many_handles:
		prof_many.set_entity_velocity(int(handle), Vector3(0.0, 0.0, 3.0))
	prof_many.debug_force_tick(1.0 / 30.0)
	var many_all_moving_profile: Dictionary = prof_many.get_stage_profile()
	_check(
		int(many_all_moving_profile.get("slots_scanned", -1)) == 0
			and int(many_all_moving_profile.get("frozen_slots_scanned", -1)) == 300
			and int(many_all_moving_profile.get("far_entities", -1)) == 300
			and int(many_all_moving_profile.get("dirty_entities", -1)) == 300
			and int(many_all_moving_profile.get("far_layers", -1)) == 1
			and int(many_all_moving_profile.get("transforms_written", -1)) == 300
			and int(many_all_moving_profile.get("multi_mesh_uploads", -1)) == 1
			and int(many_all_moving_profile.get("buffer_upload_bytes", -1)) == 512 * 12 * 4,
		"T26: all-moving incremental path handles multiple 256-entity chunks"
	)
	prof_many.free()

	# T27: authored far-visual proxies (Phase 2B-1). Source geometry stays on
	# active nodes; explicit NodePath proxy maps replace only far layers with
	# source-resolved materials and proxy-derived bounds.
	var proxy_multi_scene := FarCases.make_multi_mesh_scene()
	var proxy_null_scene := ProxyCases.make_null_material_scene()
	var proxy_null_mesh := ProxyCases.null_material_proxy()

	# --- Single-source proxy, bounds, transitions, external deletion rebuild ---
	var t27_pm := BubbleLODManager.new()
	root.add_child(t27_pm)
	t27_pm.activate_radius = 150.0
	t27_pm.deactivate_radius = 180.0
	t27_pm.spawn_budget_per_frame = 16
	t27_pm.far_visual_radius = 450.0
	t27_pm.pool_allow_grow = false
	t27_pm.connect("entity_activated", Callable(self, "_on_activated"))
	var bounds_scene := FarCases.make_large_offset_scene()
	var bounds_proxies := ProxyCases.make_bounds_proxy_map()
	var bounds_proxy: Mesh = bounds_proxies[NodePath("HugeOffset")]
	t27_pm.register_archetype("single_proxy", bounds_scene, 1, bounds_proxies)
	t27_pm.register_archetype("legacy_no_proxy", bounds_scene, 1)
	var single_cycle := _proxy_freeze_cycle(t27_pm, "single_proxy", Vector3(10, 0, 0), 0.7)
	var single_active: Array = single_cycle["active"]
	var single_far := t27_pm.get_node_or_null("FarVisual_single_proxy") as MultiMeshInstance3D
	var single_far_mesh: Mesh = single_far.multimesh.mesh if single_far != null and single_far.multimesh != null else null
	_check(
		int(single_cycle["handle"]) != 0 and single_cycle["node"] != null
			and single_active.size() == 1
			and single_active[0]["mesh"] != bounds_proxy
			and single_active[0]["materials"][0] != null
			and single_far != null and single_far_mesh == bounds_proxy
			and single_far.material_override == single_active[0]["materials"][0]
			and t27_pm.get_state(int(single_cycle["handle"])).get("state", "") == "frozen"
			and int(t27_pm.debug_stats().get("far_visual", -1)) == 1,
		"T27: single source proxy renders on frozen far layer with source material; active uses source"
	)
	var single_proxy_bounds_ok := false
	var single_source_outside := false
	if single_far != null and single_far.multimesh != null and single_far.multimesh.visible_instance_count == 1:
		var active_xform: Transform3D = single_active[0]["transform"]
		var far_aabb: AABB = single_far.multimesh.get_custom_aabb()
		single_proxy_bounds_ok = true
		for corner in FarCases.aabb_corners(bounds_proxy.get_aabb()):
			if not _point_in_aabb(far_aabb, active_xform * corner, 0.05):
				single_proxy_bounds_ok = false
		for corner in FarCases.aabb_corners((single_active[0]["mesh"] as Mesh).get_aabb()):
			if not _point_in_aabb(far_aabb, active_xform * corner, 0.05):
				single_source_outside = true
	_check(
		single_proxy_bounds_ok and single_source_outside,
		"T27: single proxy bounds come from proxy geometry, not source bounds"
	)
	# Reactivate: original scene and geometry return; far layer hides.
	_captured_node = null
	t27_pm.debug_set_focus(Vector3(10, 0, 0))
	t27_pm.debug_force_tick(1.0 / 30.0)
	var restored_node: Node3D = _captured_node
	var restored_meshes: Array = FarCases.visible_mesh_instances(restored_node) if restored_node != null else []
	var restored_mesh: Mesh = (restored_meshes[0] as MeshInstance3D).mesh if restored_meshes.size() == 1 else null
	_check(
		restored_node != null and restored_mesh != null and restored_meshes.size() == 1
			and restored_mesh == single_active[0]["mesh"]
			and restored_mesh != bounds_proxy
			and single_far != null and not single_far.is_visible_in_tree()
			and int(t27_pm.debug_stats().get("far_visual", -1)) == 0
			and t27_pm.get_state(int(single_cycle["handle"])).get("state", "") == "active",
		"T27: frozen/far -> active restores original source scene and hides far proxy"
	)
	# External deletion of the proxied far layer rebuilds with the same proxy.
	t27_pm.debug_set_focus(Vector3(310, 0, 0))
	t27_pm.debug_force_tick(1.0 / 30.0)
	var old_far := t27_pm.get_node_or_null("FarVisual_single_proxy") as MultiMeshInstance3D
	var old_far_id: int = old_far.get_instance_id() if old_far != null else 0
	if old_far != null:
		old_far.free()
	t27_pm.debug_force_tick(1.0 / 30.0)
	var rebuilt_far := t27_pm.get_node_or_null("FarVisual_single_proxy") as MultiMeshInstance3D
	var rebuilt_far_mesh: Mesh = rebuilt_far.multimesh.mesh if rebuilt_far != null and rebuilt_far.multimesh != null else null
	_check(
		old_far_id != 0 and rebuilt_far != null and rebuilt_far.get_instance_id() != old_far_id
			and rebuilt_far_mesh == bounds_proxy
			and int(t27_pm.debug_stats().get("far_visual", -1)) == 1,
		"T27: externally deleted proxied far layer rebuilds with the configured proxy"
	)

	# Legacy 3-argument registration (no proxies) still falls back to source mesh.
	var legacy_cycle := _proxy_freeze_cycle(t27_pm, "legacy_no_proxy", Vector3(1000, 0, 0), 0.2)
	var legacy_active: Array = legacy_cycle["active"]
	var legacy_far := t27_pm.get_node_or_null("FarVisual_legacy_no_proxy") as MultiMeshInstance3D
	var legacy_far_mesh: Mesh = legacy_far.multimesh.mesh if legacy_far != null and legacy_far.multimesh != null else null
	var legacy_far_bounds_ok := legacy_far != null and legacy_far.multimesh != null
	if legacy_far_bounds_ok:
		var legacy_aabb: AABB = legacy_far.multimesh.get_custom_aabb()
		for corner in FarCases.aabb_corners((legacy_active[0]["mesh"] as Mesh).get_aabb()):
			if not _point_in_aabb(legacy_aabb, (legacy_active[0]["transform"] as Transform3D) * corner, 0.05):
				legacy_far_bounds_ok = false
	_check(
		int(legacy_cycle["handle"]) != 0 and legacy_active.size() == 1
			and legacy_far != null and legacy_far_mesh == legacy_active[0]["mesh"]
			and legacy_far.material_override == null
			and legacy_far_bounds_ok,
		"T27: archetype registered without proxies still uses source mesh fallback"
	)
	t27_pm.free()

	# --- Nested transforms, multi-surface, multi-mesh, partial fallback, root mesh,
	#     overlay preservation and null source material ---
	var nm := BubbleLODManager.new()
	root.add_child(nm)
	nm.activate_radius = 150.0
	nm.deactivate_radius = 180.0
	nm.spawn_budget_per_frame = 16
	nm.far_visual_radius = 450.0
	nm.pool_allow_grow = false
	nm.connect("entity_activated", Callable(self, "_on_activated"))
	var nested_scene := FarCases.make_nested_transform_scene()
	var nested_proxies := ProxyCases.nested_proxy_map()
	var nested_proxy_mesh: Mesh = nested_proxies[NodePath("OffsetGroup/Surfaces")]
	var multi_proxies := ProxyCases.benchmark_proxy_map("multi")
	var multi_sphere_proxy: Mesh = multi_proxies[NodePath("OverriddenSphere")]
	var multi_quad_proxy: Mesh = multi_proxies[NodePath("Group/EmbeddedSurfaces")]
	var partial_proxies := { NodePath("OverriddenSphere"): multi_sphere_proxy }
	var overlay_scene := ProxyCases.make_overlay_scene()
	var overlay_proxies := ProxyCases.overlay_proxy_map()
	var overlay_proxy_mesh: Mesh = overlay_proxies[NodePath("OverlayMesh")]
	var overlay_material: Material = FarCases.unshaded_material(Color(0.9, 0.9, 0.1))
	var root_proxy_mesh: Mesh = ProxyCases.low_poly_sphere(1.4, 2.8, FarCases.unshaded_material(Color(1.0, 0.0, 1.0)))
	nm.register_archetype("nested_proxy", nested_scene, 1, nested_proxies)
	nm.register_archetype("multi_proxy", proxy_multi_scene, 2, multi_proxies)
	nm.register_archetype("partial_proxy", proxy_multi_scene, 2, partial_proxies)
	nm.register_archetype("overlay_proxy", overlay_scene, 1, overlay_proxies)
	nm.register_archetype("null_material", proxy_null_scene, 1, { NodePath("NoMaterialMesh"): proxy_null_mesh })
	nm.register_archetype("root_proxy", load("res://Wanderer.tscn") as PackedScene, 1, { NodePath("."): root_proxy_mesh })

	# Nested transforms + multi-surface source override -> private proxy copy.
	var nested_cycle := _proxy_freeze_cycle(nm, "nested_proxy", Vector3(1000, 0, 0), 0.7)
	var t27_nested_active: Array = nested_cycle["active"]
	var t27_nested_far := nm.get_node_or_null("FarVisual_nested_proxy") as MultiMeshInstance3D
	var t27_nested_far_mesh: Mesh = t27_nested_far.multimesh.mesh if t27_nested_far != null and t27_nested_far.multimesh != null else null
	var t27_nested_bounds_ok := false
	if t27_nested_far != null and t27_nested_far.multimesh != null and t27_nested_far.multimesh.visible_instance_count == 1:
		var nested_aabb: AABB = t27_nested_far.multimesh.get_custom_aabb()
		t27_nested_bounds_ok = true
		for corner in FarCases.aabb_corners(nested_proxy_mesh.get_aabb()):
			if not _point_in_aabb(nested_aabb, (t27_nested_active[0]["transform"] as Transform3D) * corner, 0.05):
				t27_nested_bounds_ok = false
	_check(
		t27_nested_active.size() == 1 and t27_nested_far != null and t27_nested_far_mesh != null
			and t27_nested_far_mesh != t27_nested_active[0]["mesh"]
			and t27_nested_far_mesh != nested_proxy_mesh
			and t27_nested_far_mesh.get_surface_count() == 2
			and t27_nested_far.material_override == null
			and t27_nested_far_mesh.surface_get_material(0) == t27_nested_active[0]["materials"][0]
			and t27_nested_far_mesh.surface_get_material(1) == t27_nested_active[0]["materials"][1]
			and nested_proxy_mesh.surface_get_material(0) != t27_nested_active[0]["materials"][0]
			and nested_proxy_mesh.surface_get_material(1) != t27_nested_active[0]["materials"][1],
		"T27: nested proxy bakes source multi-surface materials into a private copy without mutating proxy"
	)
	_check(
		t27_nested_bounds_ok,
		"T27: nested proxy bounds enclose transformed proxy geometry"
	)

	# Multi-mesh: separate proxy per visible source child; hidden child skipped.
	var multi_cycle := _proxy_freeze_cycle(nm, "multi_proxy", Vector3(2000, 0, 0), -0.4)
	var t27_multi_active: Array = multi_cycle["active"]
	var t27_multi_far_1 := nm.get_node_or_null("FarVisual_multi_proxy") as MultiMeshInstance3D
	var t27_multi_far_2 := nm.get_node_or_null("FarVisual_multi_proxy_2") as MultiMeshInstance3D
	var t27_multi_far_3 := nm.get_node_or_null("FarVisual_multi_proxy_3") as MultiMeshInstance3D
	var multi_mesh_1: Mesh = t27_multi_far_1.multimesh.mesh if t27_multi_far_1 != null and t27_multi_far_1.multimesh != null else null
	var multi_mesh_2: Mesh = t27_multi_far_2.multimesh.mesh if t27_multi_far_2 != null and t27_multi_far_2.multimesh != null else null
	var t27_multi_bounds_ok := false
	if t27_multi_active.size() == 2 and t27_multi_far_1 != null and t27_multi_far_2 != null \
			and t27_multi_far_1.multimesh != null and t27_multi_far_2.multimesh != null \
			and t27_multi_far_1.multimesh.visible_instance_count == 1 and t27_multi_far_2.multimesh.visible_instance_count == 1:
		t27_multi_bounds_ok = true
		var multi_aabb_1: AABB = t27_multi_far_1.multimesh.get_custom_aabb()
		var multi_aabb_2: AABB = t27_multi_far_2.multimesh.get_custom_aabb()
		for corner in FarCases.aabb_corners(multi_sphere_proxy.get_aabb()):
			if not _point_in_aabb(multi_aabb_1, (t27_multi_active[0]["transform"] as Transform3D) * corner, 0.05):
				t27_multi_bounds_ok = false
		for corner in FarCases.aabb_corners(multi_quad_proxy.get_aabb()):
			if not _point_in_aabb(multi_aabb_2, (t27_multi_active[1]["transform"] as Transform3D) * corner, 0.05):
				t27_multi_bounds_ok = false
	_check(
		t27_multi_active.size() == 2 and t27_multi_far_1 != null and t27_multi_far_2 != null and t27_multi_far_3 == null
			and multi_mesh_1 == multi_sphere_proxy and multi_mesh_1 != t27_multi_active[0]["mesh"]
			and t27_multi_far_1.material_override == t27_multi_active[0]["materials"][0]
			and multi_mesh_2 != null and multi_mesh_2 != t27_multi_active[1]["mesh"] and multi_mesh_2 != multi_quad_proxy
			and t27_multi_far_2.material_override == null
			and multi_mesh_2.surface_get_material(0) == t27_multi_active[1]["materials"][0]
			and multi_mesh_2.surface_get_material(1) == t27_multi_active[1]["materials"][1]
			and multi_quad_proxy.surface_get_material(0) != t27_multi_active[1]["materials"][0]
			and multi_quad_proxy.surface_get_material(1) != t27_multi_active[1]["materials"][1],
		"T27: multi-mesh proxies map per source path, preserve source materials and skip hidden mesh"
	)
	_check(
		t27_multi_bounds_ok,
		"T27: multi-mesh proxy bounds enclose per-child transformed proxy geometry"
	)

	# Partial proxy map: unmapped visible layer falls back to source mesh.
	var partial_cycle := _proxy_freeze_cycle(nm, "partial_proxy", Vector3(3000, 0, 0), 0.2)
	var partial_active: Array = partial_cycle["active"]
	var partial_far_1 := nm.get_node_or_null("FarVisual_partial_proxy") as MultiMeshInstance3D
	var partial_far_2 := nm.get_node_or_null("FarVisual_partial_proxy_2") as MultiMeshInstance3D
	var partial_far_3 := nm.get_node_or_null("FarVisual_partial_proxy_3") as MultiMeshInstance3D
	var partial_mesh_1: Mesh = partial_far_1.multimesh.mesh if partial_far_1 != null and partial_far_1.multimesh != null else null
	var partial_mesh_2: Mesh = partial_far_2.multimesh.mesh if partial_far_2 != null and partial_far_2.multimesh != null else null
	_check(
		partial_active.size() == 2 and partial_far_1 != null and partial_far_2 != null and partial_far_3 == null
			and partial_mesh_1 == multi_sphere_proxy and partial_mesh_1 != partial_active[0]["mesh"]
			and partial_far_2.material_override == null
			and partial_mesh_2 == partial_active[1]["mesh"]
			and partial_mesh_2.surface_get_material(0) == partial_active[1]["materials"][0]
			and partial_mesh_2.surface_get_material(1) == partial_active[1]["materials"][1],
		"T27: partial proxy map keeps per-layer source fallback and hidden-mesh exclusion"
	)

	# Root MeshInstance3D source uses relative path ".".
	var root_cycle := _proxy_freeze_cycle(nm, "root_proxy", Vector3(4000, 0, 0), 0.35)
	var root_active: Array = root_cycle["active"]
	var root_far := nm.get_node_or_null("FarVisual_root_proxy") as MultiMeshInstance3D
	var root_far_mesh: Mesh = root_far.multimesh.mesh if root_far != null and root_far.multimesh != null else null
	var root_bounds_ok := false
	if root_far != null and root_far.multimesh != null and root_far.multimesh.visible_instance_count == 1 and root_active.size() == 1:
		var root_aabb: AABB = root_far.multimesh.get_custom_aabb()
		root_bounds_ok = true
		for corner in FarCases.aabb_corners(root_proxy_mesh.get_aabb()):
			if not _point_in_aabb(root_aabb, (root_active[0]["transform"] as Transform3D) * corner, 0.05):
				root_bounds_ok = false
	_check(
		root_active.size() == 1 and root_far != null and root_far_mesh == root_proxy_mesh
			and root_far_mesh != root_active[0]["mesh"]
			and root_far.material_override == root_active[0]["materials"][0]
			and root_bounds_ok,
		"T27: root MeshInstance3D proxy resolves via relative path '.' and uses source material"
	)

	# material_overlay comes from the source MeshInstance3D and survives proxying.
	var overlay_cycle := _proxy_freeze_cycle(nm, "overlay_proxy", Vector3(5000, 0, 0), 0.0)
	var overlay_active: Array = overlay_cycle["active"]
	var overlay_active_node: Node3D = overlay_cycle["node"]
	var overlay_far := nm.get_node_or_null("FarVisual_overlay_proxy") as MultiMeshInstance3D
	var overlay_far_mesh: Mesh = overlay_far.multimesh.mesh if overlay_far != null and overlay_far.multimesh != null else null
	var source_overlay: Material = null
	if overlay_active_node != null:
		source_overlay = (overlay_active_node.get_node("OverlayMesh") as MeshInstance3D).material_overlay
	_check(
		overlay_active.size() == 1 and overlay_far != null and overlay_far_mesh == overlay_proxy_mesh
			and overlay_far.material_override == overlay_active[0]["materials"][0]
			and overlay_proxy_mesh.get_aabb().size.z == 0.0
			and overlay_far.material_overlay != null and overlay_far.material_overlay == source_overlay
			and overlay_far.material_overlay != overlay_material,
		"T27: zero-thickness planar proxy accepted and source material_overlay preserved"
	)

	# Null source active material must clear a proxy's embedded material.
	var null_cycle := _proxy_freeze_cycle(nm, "null_material", Vector3(6000, 0, 0), 0.0)
	var null_active: Array = null_cycle["active"]
	var null_far := nm.get_node_or_null("FarVisual_null_material") as MultiMeshInstance3D
	var null_far_mesh: Mesh = null_far.multimesh.mesh if null_far != null and null_far.multimesh != null else null
	var null_far_bounds_ok := false
	if null_far != null and null_far.multimesh != null and null_far.multimesh.visible_instance_count == 1 and null_active.size() == 1:
		var null_aabb: AABB = null_far.multimesh.get_custom_aabb()
		null_far_bounds_ok = true
		for corner in FarCases.aabb_corners(proxy_null_mesh.get_aabb()):
			if not _point_in_aabb(null_aabb, (null_active[0]["transform"] as Transform3D) * corner, 0.05):
				null_far_bounds_ok = false
	_check(
		null_active.size() == 1 and null_active[0]["materials"][0] == null
			and null_far != null and null_far_mesh != null and null_far_mesh != proxy_null_mesh
			and null_far.material_override == null
			and null_far_mesh.get_surface_count() == 1
			and null_far_mesh.surface_get_material(0) == null
			and proxy_null_mesh.surface_get_material(0) != null
			and null_far_bounds_ok,
		"T27: null source material clears proxy embedded material (source material null wins)"
	)
	nm.free()

	# --- Invalid proxy mappings fail atomically without registering the name ---
	var inv := BubbleLODManager.new()
	root.add_child(inv)
	inv.activate_radius = 150.0
	inv.deactivate_radius = 180.0
	inv.spawn_budget_per_frame = 16
	inv.far_visual_radius = 450.0
	inv.pool_allow_grow = false
	var inv_two_surface := ProxyCases.two_surface_triangle_proxy()
	var inv_cases: Array = [
		["non_nodepath_key", proxy_null_scene, { "NoMaterialMesh": proxy_null_mesh }],
		["unknown_path", proxy_null_scene, { NodePath("Missing"): proxy_null_mesh }],
		["parent_traversal", proxy_null_scene, { NodePath("../NoMaterialMesh"): proxy_null_mesh }],
		["nested_parent_traversal", proxy_null_scene, { NodePath("NoMaterialMesh/../NoMaterialMesh"): proxy_null_mesh }],
		["absolute_path", proxy_null_scene, { NodePath("/root/NullRoot/NoMaterialMesh"): proxy_null_mesh }],
		["subname_path", proxy_null_scene, { NodePath("NoMaterialMesh:foo"): proxy_null_mesh }],
		["empty_path", proxy_null_scene, { NodePath(""): proxy_null_mesh }],
		["non_layer_root", proxy_null_scene, { NodePath("."): proxy_null_mesh }],
		["null_value", proxy_null_scene, { NodePath("NoMaterialMesh"): null }],
		["wrong_value_type", proxy_null_scene, { NodePath("NoMaterialMesh"): StandardMaterial3D.new() }],
		["surface_mismatch", proxy_null_scene, { NodePath("NoMaterialMesh"): inv_two_surface }],
		["zero_surface_proxy", proxy_null_scene, { NodePath("NoMaterialMesh"): ArrayMesh.new() }],
		["zero_extent_bounds", proxy_null_scene, { NodePath("NoMaterialMesh"): ProxyCases.zero_extent_proxy() }],
		["hidden_mesh", proxy_multi_scene, { NodePath("HiddenMesh"): inv_two_surface }],
		["non_mesh_node", proxy_multi_scene, { NodePath("Group"): inv_two_surface }],
		["duplicate_alias", proxy_multi_scene, {
			NodePath("Group/EmbeddedSurfaces"): inv_two_surface,
			NodePath("./Group/EmbeddedSurfaces"): inv_two_surface,
		}],
	]
	var nan_bounds_mesh := BadBoundsMesh.new()
	nan_bounds_mesh.bounds = AABB(Vector3(NAN, 0.0, 0.0), Vector3.ONE)
	var negative_bounds_mesh := BadBoundsMesh.new()
	negative_bounds_mesh.bounds = AABB(Vector3.ZERO, Vector3(1.0, -1.0, 1.0))
	inv_cases.append(["non_finite_bounds", proxy_null_scene, { NodePath("NoMaterialMesh"): nan_bounds_mesh }])
	inv_cases.append(["negative_bounds", proxy_null_scene, { NodePath("NoMaterialMesh"): negative_bounds_mesh }])
	for entry in inv_cases:
		var inv_name := "inv_" + String(entry[0])
		inv.register_archetype(inv_name, entry[1] as PackedScene, 1, entry[2] as Dictionary)
		_check(
			int(inv.spawn(inv_name, Vector3.ZERO, 0.0)) == 0
				and int(inv.debug_stats().get("total", -1)) == 0,
			"T27: invalid proxy case '%s' is rejected without registration" % String(entry[0])
		)
	# The failed "inv_unknown_path" attempt did not consume the archetype name.
	inv.register_archetype("inv_unknown_path", proxy_null_scene, 1, { NodePath("NoMaterialMesh"): proxy_null_mesh })
	var recovered_handle := int(inv.spawn("inv_unknown_path", Vector3.ZERO, 0.0))
	_check(
		recovered_handle != 0 and int(inv.debug_stats().get("total", -1)) == 1,
		"T27: rejected proxy registration leaves name and manager state reusable"
	)
	inv.free()

	# --- Registration configuration equality / rejection ---
	var cfg := BubbleLODManager.new()
	root.add_child(cfg)
	cfg.activate_radius = 150.0
	cfg.deactivate_radius = 180.0
	cfg.spawn_budget_per_frame = 16
	cfg.far_visual_radius = 450.0
	cfg.pool_allow_grow = false
	cfg.connect("entity_activated", Callable(self, "_on_activated"))
	var cfg_scene := FarCases.make_multi_mesh_scene()
	var cfg_proxies := ProxyCases.benchmark_proxy_map("multi")
	cfg.register_archetype("cfg_proxy", cfg_scene, 2, cfg_proxies)
	cfg.register_archetype("cfg_legacy", cfg_scene, 2)
	var cfg_cycle := _proxy_freeze_cycle(cfg, "cfg_proxy", Vector3(1000, 0, 0), 0.1)
	var cfg_far_1 := cfg.get_node_or_null("FarVisual_cfg_proxy") as MultiMeshInstance3D
	var cfg_far_2 := cfg.get_node_or_null("FarVisual_cfg_proxy_2") as MultiMeshInstance3D
	var cfg_id_1: int = cfg_far_1.get_instance_id() if cfg_far_1 != null else 0
	var cfg_id_2: int = cfg_far_2.get_instance_id() if cfg_far_2 != null else 0
	var cfg_mesh_1: Mesh = cfg_far_1.multimesh.mesh if cfg_far_1 != null and cfg_far_1.multimesh != null else null
	var cfg_pool_before: int = int(cfg.debug_stats().get("pool_free", {}).get("cfg_proxy", -1))
	# Same scene + same semantic proxy config (reordered dictionary) -> idempotent success.
	var cfg_proxies_reordered := {
		NodePath("Group/EmbeddedSurfaces"): cfg_proxies[NodePath("Group/EmbeddedSurfaces")],
		NodePath("OverriddenSphere"): cfg_proxies[NodePath("OverriddenSphere")],
	}
	cfg.register_archetype("cfg_proxy", cfg_scene, 77, cfg_proxies_reordered)
	var cfg_far_1_after := cfg.get_node_or_null("FarVisual_cfg_proxy") as MultiMeshInstance3D
	var cfg_far_2_after := cfg.get_node_or_null("FarVisual_cfg_proxy_2") as MultiMeshInstance3D
	_check(
		cfg_far_1_after != null and cfg_far_2_after != null
			and cfg_far_1_after.get_instance_id() == cfg_id_1
			and cfg_far_2_after.get_instance_id() == cfg_id_2
			and cfg_far_1_after.multimesh.mesh == cfg_mesh_1
			and int(cfg.debug_stats().get("pool_free", {}).get("cfg_proxy", -1)) == cfg_pool_before
			and int(cfg.debug_stats().get("far_visual", -1)) == 1,
		"T27: same scene + same proxy configuration is idempotent and does not rebuild layers"
	)
	# Same scene + different proxy resource/config -> rejected, runtime untouched.
	var cfg_diff_map := {
		NodePath("OverriddenSphere"): ProxyCases.low_poly_sphere(0.6, 1.2, FarCases.unshaded_material(Color(1, 0, 0)), 6, 3),
		NodePath("Group/EmbeddedSurfaces"): cfg_proxies[NodePath("Group/EmbeddedSurfaces")],
	}
	cfg.register_archetype("cfg_proxy", cfg_scene, 2, cfg_diff_map)
	cfg.register_archetype("cfg_proxy", cfg_scene, 2)
	cfg.register_archetype("cfg_proxy", proxy_null_scene, 2, cfg_proxies)
	var cfg_far_1_rejected := cfg.get_node_or_null("FarVisual_cfg_proxy") as MultiMeshInstance3D
	var cfg_far_2_rejected := cfg.get_node_or_null("FarVisual_cfg_proxy_2") as MultiMeshInstance3D
	_check(
		cfg_far_1_rejected != null and cfg_far_2_rejected != null
			and cfg_far_1_rejected.get_instance_id() == cfg_id_1
			and cfg_far_2_rejected.get_instance_id() == cfg_id_2
			and cfg_far_1_rejected.multimesh.mesh == cfg_mesh_1
			and int(cfg.debug_stats().get("pool_free", {}).get("cfg_proxy", -1)) == cfg_pool_before
			and cfg.get_state(int(cfg_cycle["handle"])).get("state", "") == "frozen",
		"T27: same scene with different/missing proxies or different scene is rejected without mutation"
	)
	# Existing no-proxy archetype: same-scene 3-arg call is idempotent; adding proxies is rejected.
	var cfg_legacy_cycle := _proxy_freeze_cycle(cfg, "cfg_legacy", Vector3(2000, 0, 0), 0.2)
	var cfg_legacy_far_1 := cfg.get_node_or_null("FarVisual_cfg_legacy") as MultiMeshInstance3D
	var cfg_legacy_far_2 := cfg.get_node_or_null("FarVisual_cfg_legacy_2") as MultiMeshInstance3D
	var cfg_legacy_id_1: int = cfg_legacy_far_1.get_instance_id() if cfg_legacy_far_1 != null else 0
	var cfg_legacy_mesh_1: Mesh = cfg_legacy_far_1.multimesh.mesh if cfg_legacy_far_1 != null and cfg_legacy_far_1.multimesh != null else null
	cfg.register_archetype("cfg_legacy", cfg_scene, 99)
	cfg.register_archetype("cfg_legacy", cfg_scene, 2, cfg_proxies)
	var cfg_legacy_far_1_after := cfg.get_node_or_null("FarVisual_cfg_legacy") as MultiMeshInstance3D
	var cfg_legacy_far_2_after := cfg.get_node_or_null("FarVisual_cfg_legacy_2") as MultiMeshInstance3D
	_check(
		cfg_legacy_far_1_after != null and cfg_legacy_far_2_after != null
			and cfg_legacy_far_1_after.get_instance_id() == cfg_legacy_id_1
			and cfg_legacy_far_1_after.multimesh.mesh == cfg_legacy_mesh_1
			and cfg_legacy_far_1_after.multimesh.mesh == cfg_legacy_cycle["active"][0]["mesh"]
			and cfg_legacy_far_2_after.multimesh.mesh == cfg_legacy_cycle["active"][1]["mesh"],
		"T27: no-proxy registration stays idempotent; adding proxies later is rejected"
	)
	cfg.free()

	# --- Save/load compatibility: proxies are visual registration config, not snapshot state ---
	var save_proxy_mgr := BubbleLODManager.new()
	root.add_child(save_proxy_mgr)
	save_proxy_mgr.activate_radius = 150.0
	save_proxy_mgr.deactivate_radius = 180.0
	save_proxy_mgr.spawn_budget_per_frame = 16
	save_proxy_mgr.far_visual_radius = 450.0
	save_proxy_mgr.pool_allow_grow = false
	var save_scene := FarCases.make_multi_mesh_scene()
	var save_proxies := ProxyCases.benchmark_proxy_map("multi")
	var save_quad_proxy: Mesh = save_proxies[NodePath("Group/EmbeddedSurfaces")]
	save_proxy_mgr.register_archetype("saved_proxy", save_scene, 2, save_proxies)
	var saved_active := int(save_proxy_mgr.spawn("saved_proxy", Vector3(10, 0, 0), 0.3))
	var saved_far := int(save_proxy_mgr.spawn("saved_proxy", Vector3(300, 0, 0), 0.7))
	save_proxy_mgr.debug_set_focus(Vector3(10, 0, 0))
	save_proxy_mgr.debug_force_tick(1.0 / 30.0)
	var proxy_save_path := "user://bubble_lod_proxy_test.bin"
	var save_ok := save_proxy_mgr.save_world(proxy_save_path) == OK
	_check(
		saved_active != 0 and saved_far != 0 and save_ok
			and int(save_proxy_mgr.debug_stats().get("active", -1)) == 1
			and int(save_proxy_mgr.debug_stats().get("far_visual", -1)) == 1,
		"T27: proxy archetype snapshot saves with existing v2 format"
	)
	save_proxy_mgr.free()

	var load_proxy_mgr := BubbleLODManager.new()
	root.add_child(load_proxy_mgr)
	load_proxy_mgr.activate_radius = 150.0
	load_proxy_mgr.deactivate_radius = 180.0
	load_proxy_mgr.spawn_budget_per_frame = 16
	load_proxy_mgr.far_visual_radius = 450.0
	load_proxy_mgr.pool_allow_grow = false
	load_proxy_mgr.connect("entity_activated", Callable(self, "_on_activated"))
	load_proxy_mgr.register_archetype("saved_proxy", save_scene, 2, save_proxies)
	var load_proxy_ok := load_proxy_mgr.load_world(proxy_save_path) == OK
	_captured_node = null
	load_proxy_mgr.debug_set_focus(Vector3(10, 0, 0))
	load_proxy_mgr.debug_force_tick(1.0 / 30.0)
	var loaded_active_node: Node3D = _captured_node
	var loaded_active_meshes: Array = FarCases.visible_mesh_instances(loaded_active_node) if loaded_active_node != null else []
	var load_far_1 := load_proxy_mgr.get_node_or_null("FarVisual_saved_proxy") as MultiMeshInstance3D
	var load_far_2 := load_proxy_mgr.get_node_or_null("FarVisual_saved_proxy_2") as MultiMeshInstance3D
	var load_mesh_1: Mesh = load_far_1.multimesh.mesh if load_far_1 != null and load_far_1.multimesh != null else null
	var load_mesh_2: Mesh = load_far_2.multimesh.mesh if load_far_2 != null and load_far_2.multimesh != null else null
	var load_source_quad: Mesh = (loaded_active_meshes[1] as MeshInstance3D).mesh if loaded_active_meshes.size() == 2 else null
	_check(
		load_proxy_ok and loaded_active_node != null and loaded_active_meshes.size() == 2
			and load_far_1 != null and load_far_2 != null
			and load_mesh_1 == save_proxies[NodePath("OverriddenSphere")]
			and load_mesh_1 != (loaded_active_meshes[0] as MeshInstance3D).mesh
			and load_mesh_2 != null and load_mesh_2 != load_source_quad
			and load_mesh_2 != save_quad_proxy
			and load_source_quad != null
			and load_mesh_2.surface_get_material(0) == load_source_quad.surface_get_material(0)
			and load_mesh_2.surface_get_material(1) == load_source_quad.surface_get_material(1)
			and int(load_proxy_mgr.debug_stats().get("active", -1)) == 1
			and int(load_proxy_mgr.debug_stats().get("far_visual", -1)) == 1,
		"T27: snapshot loads with proxies registered and preserves proxied far visuals"
	)
	load_proxy_mgr.free()

	var load_plain_mgr := BubbleLODManager.new()
	root.add_child(load_plain_mgr)
	load_plain_mgr.activate_radius = 150.0
	load_plain_mgr.deactivate_radius = 180.0
	load_plain_mgr.spawn_budget_per_frame = 16
	load_plain_mgr.far_visual_radius = 450.0
	load_plain_mgr.pool_allow_grow = false
	load_plain_mgr.connect("entity_activated", Callable(self, "_on_activated"))
	load_plain_mgr.register_archetype("saved_proxy", save_scene, 2)
	var load_plain_ok := load_plain_mgr.load_world(proxy_save_path) == OK
	_captured_node = null
	load_plain_mgr.debug_set_focus(Vector3(10, 0, 0))
	load_plain_mgr.debug_force_tick(1.0 / 30.0)
	var plain_active_node: Node3D = _captured_node
	var plain_active_meshes: Array = FarCases.visible_mesh_instances(plain_active_node) if plain_active_node != null else []
	var plain_far_1 := load_plain_mgr.get_node_or_null("FarVisual_saved_proxy") as MultiMeshInstance3D
	var plain_far_2 := load_plain_mgr.get_node_or_null("FarVisual_saved_proxy_2") as MultiMeshInstance3D
	var plain_mesh_1: Mesh = plain_far_1.multimesh.mesh if plain_far_1 != null and plain_far_1.multimesh != null else null
	var plain_mesh_2: Mesh = plain_far_2.multimesh.mesh if plain_far_2 != null and plain_far_2.multimesh != null else null
	_check(
		load_plain_ok and plain_active_node != null and plain_active_meshes.size() == 2
			and plain_far_1 != null and plain_far_2 != null
			and plain_mesh_1 == plain_active_meshes[0].mesh
			and plain_far_1.multimesh.mesh != save_proxies[NodePath("OverriddenSphere")]
			and plain_far_2.multimesh.mesh == plain_active_meshes[1].mesh
			and int(load_plain_mgr.debug_stats().get("active", -1)) == 1
			and int(load_plain_mgr.debug_stats().get("far_visual", -1)) == 1,
		"T27: same snapshot also loads into a no-proxy registration using source fallback"
	)
	load_plain_mgr.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(proxy_save_path))

	# T28: far-band dirty tracking, clean fast path, incremental membership-stable
	# updates, bounded conservative bounds, layer recovery, radius/focus/load and
	# signal-driven mutation invalidation (Phase 2B-3).
	var t28_single := BubbleLODManager.new()
	root.add_child(t28_single)
	t28_single.activate_radius = 0.0
	t28_single.deactivate_radius = 0.0
	t28_single.spawn_budget_per_frame = 16
	t28_single.far_visual_radius = 450.0
	t28_single.pool_allow_grow = false
	t28_single.register_archetype("t28_single", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_h_a := int(t28_single.spawn("t28_single", Vector3(300.0, 0.0, 0.0), 0.0))
	var t28_h_b := int(t28_single.spawn("t28_single", Vector3(0.0, 0.0, 300.0), 0.0))
	t28_single.debug_set_focus(Vector3.ZERO)
	t28_single.debug_force_tick(1.0 / 30.0)
	var t28_far_single := t28_single.get_node_or_null("FarVisual_t28_single") as MultiMeshInstance3D
	var t28_mm_single: MultiMesh = t28_far_single.multimesh if t28_far_single != null else null
	var t28_setup_aabb: AABB = t28_mm_single.get_custom_aabb() if t28_mm_single != null else AABB()
	t28_single.set_profiling_enabled(true)
	t28_single.debug_force_tick(1.0 / 30.0)
	var t28_clean_profile: Dictionary = t28_single.get_stage_profile()
	_check(
		t28_h_a != 0 and t28_h_b != 0 and t28_mm_single != null
			and int(t28_clean_profile.get("slots_scanned", -1)) == 0
			and int(t28_clean_profile.get("frozen_slots_scanned", -1)) == 0
			and int(t28_clean_profile.get("far_entities", -1)) == 2
			and int(t28_clean_profile.get("dirty_entities", -1)) == 0
			and int(t28_clean_profile.get("far_layers", -1)) == 0
			and int(t28_clean_profile.get("far_layers_total", -1)) == 1
			and int(t28_clean_profile.get("transforms_written", -1)) == 0
			and int(t28_clean_profile.get("multi_mesh_uploads", -1)) == 0
			and int(t28_clean_profile.get("aabb_updates", -1)) == 0
			and int(t28_clean_profile.get("buffer_upload_bytes", -1)) == 0
			and int(t28_clean_profile.get("visibility_writes", -1)) == 0
			and t28_mm_single.get_custom_aabb() == t28_setup_aabb
			and int(t28_single.debug_stats().get("far_visual", -1)) == 2,
		"T28: clean unchanged tick skips all far scan/transform/bounds/upload/AABB/visibility work"
	)
	t28_single.set_entity_velocity(t28_h_a, Vector3(3.0, 0.0, 0.0))
	t28_single.debug_force_tick(1.0 / 30.0)
	var t28_sparse_profile: Dictionary = t28_single.get_stage_profile()
	var t28_sparse_aabb: AABB = t28_mm_single.get_custom_aabb()
	_check(
		int(t28_sparse_profile.get("slots_scanned", -1)) == 0
			and int(t28_sparse_profile.get("frozen_slots_scanned", -1)) == 1
			and int(t28_sparse_profile.get("far_entities", -1)) == 2
			and int(t28_sparse_profile.get("dirty_entities", -1)) == 1
			and int(t28_sparse_profile.get("far_layers", -1)) == 1
			and int(t28_sparse_profile.get("transforms_written", -1)) == 1
			and int(t28_sparse_profile.get("multi_mesh_uploads", -1)) == 1
			and int(t28_sparse_profile.get("aabb_updates", -1)) == 1
			and int(t28_sparse_profile.get("buffer_reallocations", -1)) == 0
			and int(t28_sparse_profile.get("buffer_capacity", -1)) == 2
			and int(t28_sparse_profile.get("buffer_upload_bytes", -1)) == 2 * 12 * 4
			and t28_sparse_aabb.size.x > t28_setup_aabb.size.x + 0.01
			and int(t28_single.debug_stats().get("far_visual", -1)) == 2,
		"T28: sparse movement updates one dirty member, expands conservative bounds and uploads full buffer"
	)
	t28_single.set_entity_velocity(t28_h_a, Vector3.ZERO)
	t28_single.debug_force_tick(1.0 / 30.0)
	var t28_settled_profile: Dictionary = t28_single.get_stage_profile()
	_check(
		int(t28_settled_profile.get("dirty_entities", -1)) == 0
			and int(t28_settled_profile.get("transforms_written", -1)) == 0
			and int(t28_settled_profile.get("multi_mesh_uploads", -1)) == 0
			and int(t28_settled_profile.get("aabb_updates", -1)) == 0
			and t28_mm_single.get_custom_aabb() == t28_sparse_aabb,
		"T28: stopping sparse movement returns to zero-work clean ticks"
	)
	t28_single.free()

	# Multi-layer incremental update: one dirty entity updates each layer and
	# uploads each affected layer's full buffer.
	var t28_multi := BubbleLODManager.new()
	root.add_child(t28_multi)
	t28_multi.activate_radius = 0.0
	t28_multi.deactivate_radius = 0.0
	t28_multi.spawn_budget_per_frame = 16
	t28_multi.far_visual_radius = 450.0
	t28_multi.pool_allow_grow = false
	t28_multi.register_archetype("t28_multi", FarCases.make_multi_mesh_scene(), 0)
	var t28_m1 := int(t28_multi.spawn("t28_multi", Vector3(300.0, 0.0, 0.0), 0.1))
	t28_multi.spawn("t28_multi", Vector3(0.0, 0.0, 300.0), 0.2)
	t28_multi.spawn("t28_multi", Vector3(0.0, 0.0, -300.0), 0.3)
	t28_multi.debug_set_focus(Vector3.ZERO)
	t28_multi.debug_force_tick(1.0 / 30.0)
	var t28_multi_node_1 := t28_multi.get_node_or_null("FarVisual_t28_multi") as MultiMeshInstance3D
	var t28_multi_node_2 := t28_multi.get_node_or_null("FarVisual_t28_multi_2") as MultiMeshInstance3D
	var t28_multi_aabb_1: AABB = t28_multi_node_1.multimesh.get_custom_aabb() if t28_multi_node_1 != null else AABB()
	var t28_multi_aabb_2: AABB = t28_multi_node_2.multimesh.get_custom_aabb() if t28_multi_node_2 != null else AABB()
	t28_multi.set_profiling_enabled(true)
	t28_multi.set_entity_velocity(t28_m1, Vector3(3.0, 0.0, 0.0))
	t28_multi.debug_force_tick(1.0 / 30.0)
	var t28_multi_profile: Dictionary = t28_multi.get_stage_profile()
	_check(
		t28_m1 != 0 and t28_multi_node_1 != null and t28_multi_node_2 != null
			and int(t28_multi_profile.get("slots_scanned", -1)) == 0
			and int(t28_multi_profile.get("far_entities", -1)) == 3
			and int(t28_multi_profile.get("dirty_entities", -1)) == 1
			and int(t28_multi_profile.get("far_layers", -1)) == 2
			and int(t28_multi_profile.get("far_layers_total", -1)) == 2
			and int(t28_multi_profile.get("transforms_written", -1)) == 2
			and int(t28_multi_profile.get("multi_mesh_uploads", -1)) == 2
			and int(t28_multi_profile.get("aabb_updates", -1)) == 2
			and int(t28_multi_profile.get("buffer_capacity", -1)) == 8
			and int(t28_multi_profile.get("buffer_upload_bytes", -1)) == 8 * 12 * 4
			and t28_multi_node_1.multimesh.get_custom_aabb().size.x > t28_multi_aabb_1.size.x + 0.01
			and t28_multi_node_2.multimesh.get_custom_aabb().size.x > t28_multi_aabb_2.size.x + 0.01,
		"T28: multi-layer incremental update writes/uploads only affected layers (full-buffer uploads)"
	)
	t28_multi.free()

	# Archetype ownership and dense-index isolation: moving one archetype's far
	# entity only touches that archetype's layers; other archetypes stay clean.
	var t28_owner := BubbleLODManager.new()
	root.add_child(t28_owner)
	t28_owner.activate_radius = 0.0
	t28_owner.deactivate_radius = 0.0
	t28_owner.spawn_budget_per_frame = 16
	t28_owner.far_visual_radius = 1000.0
	t28_owner.pool_allow_grow = false
	t28_owner.register_archetype("t28_owner_single", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_owner.register_archetype("t28_owner_multi", FarCases.make_multi_mesh_scene(), 0)
	var t28_owner_s := int(t28_owner.spawn("t28_owner_single", Vector3(300.0, 0.0, 0.0), 0.0))
	var t28_owner_m := int(t28_owner.spawn("t28_owner_multi", Vector3(0.0, 0.0, 300.0), 0.1))
	t28_owner.spawn("t28_owner_multi", Vector3(0.0, 0.0, -300.0), 0.2)
	t28_owner.debug_set_focus(Vector3.ZERO)
	t28_owner.debug_force_tick(1.0 / 30.0)
	t28_owner.set_profiling_enabled(true)
	t28_owner.set_entity_velocity(t28_owner_m, Vector3(2.0, 0.0, 0.0))
	t28_owner.debug_force_tick(1.0 / 30.0)
	var t28_owner_m_profile: Dictionary = t28_owner.get_stage_profile()
	_check(
		int(t28_owner_m_profile.get("dirty_entities", -1)) == 1
			and int(t28_owner_m_profile.get("far_entities", -1)) == 3
			and int(t28_owner_m_profile.get("far_layers", -1)) == 2
			and int(t28_owner_m_profile.get("far_layers_total", -1)) == 3
			and int(t28_owner_m_profile.get("transforms_written", -1)) == 2
			and int(t28_owner_m_profile.get("multi_mesh_uploads", -1)) == 2
			and int(t28_owner_m_profile.get("slots_scanned", -1)) == 0,
		"T28: incremental dirty update resolves ownership and touches only the dirty entity's archetype layers"
	)
	t28_owner.set_entity_velocity(t28_owner_m, Vector3.ZERO)
	t28_owner.set_entity_velocity(t28_owner_s, Vector3(3.0, 0.0, 0.0))
	t28_owner.debug_force_tick(1.0 / 30.0)
	var t28_owner_s_profile: Dictionary = t28_owner.get_stage_profile()
	_check(
		int(t28_owner_s_profile.get("dirty_entities", -1)) == 1
			and int(t28_owner_s_profile.get("far_entities", -1)) == 3
			and int(t28_owner_s_profile.get("far_layers", -1)) == 1
			and int(t28_owner_s_profile.get("far_layers_total", -1)) == 3
			and int(t28_owner_s_profile.get("transforms_written", -1)) == 1
			and int(t28_owner_s_profile.get("multi_mesh_uploads", -1)) == 1
			and int(t28_owner_s_profile.get("slots_scanned", -1)) == 0,
		"T28: single-layer archetype dirty update leaves multi-layer archetype untouched"
	)
	t28_owner.free()

	# Repurposed/recycled slot, despawn membership removal, full-rebuild resync
	# and dense-index ownership after reuse.
	var t28_reuse := BubbleLODManager.new()
	root.add_child(t28_reuse)
	t28_reuse.activate_radius = 0.0
	t28_reuse.deactivate_radius = 0.0
	t28_reuse.spawn_budget_per_frame = 16
	t28_reuse.far_visual_radius = 1000.0
	t28_reuse.pool_allow_grow = false
	t28_reuse.register_archetype("t28_reuse", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_reuse.spawn("t28_reuse", Vector3(300.0, 0.0, 0.0), 0.0)
	var t28_reuse_old := int(t28_reuse.spawn("t28_reuse", Vector3(0.0, 0.0, 300.0), 0.0))
	t28_reuse.spawn("t28_reuse", Vector3(-300.0, 0.0, 0.0), 0.0)
	t28_reuse.debug_set_focus(Vector3.ZERO)
	t28_reuse.debug_force_tick(1.0 / 30.0)
	var t28_reuse_far := t28_reuse.get_node_or_null("FarVisual_t28_reuse") as MultiMeshInstance3D
	var t28_reuse_aabb_before: AABB = t28_reuse_far.multimesh.get_custom_aabb() if t28_reuse_far != null else AABB()
	_check(
		t28_reuse_old != 0 and int(t28_reuse.debug_stats().get("far_visual", -1)) == 3,
		"T28: recycled-slot setup has three far entities before despawn/reuse"
	)
	t28_reuse.set_profiling_enabled(true)
	t28_reuse.despawn(t28_reuse_old)
	var t28_reuse_new := int(t28_reuse.spawn("t28_reuse", Vector3(300.0, 0.0, 300.0), 0.0))
	t28_reuse.debug_force_tick(1.0 / 30.0)
	var t28_reuse_full_profile: Dictionary = t28_reuse.get_stage_profile()
	_check(
		t28_reuse_new != 0
			and (t28_reuse_new & 0xFFFFFFFF) == (t28_reuse_old & 0xFFFFFFFF)
			and int(t28_reuse_full_profile.get("slots_scanned", -1)) > 0
			and int(t28_reuse_full_profile.get("far_entities", -1)) == 3
			and int(t28_reuse_full_profile.get("dirty_entities", -1)) == 3
			and int(t28_reuse_full_profile.get("transforms_written", -1)) == 3
			and int(t28_reuse_full_profile.get("multi_mesh_uploads", -1)) == 1
			and int(t28_reuse.debug_stats().get("far_visual", -1)) == 3,
		"T28: despawn plus recycled-slot spawn triggers full rebuild and restores membership count"
	)
	t28_reuse.set_entity_velocity(t28_reuse_new, Vector3(0.0, 0.0, 3.0))
	t28_reuse.debug_force_tick(1.0 / 30.0)
	var t28_reuse_inc_profile: Dictionary = t28_reuse.get_stage_profile()
	var t28_reuse_aabb_after: AABB = t28_reuse_far.multimesh.get_custom_aabb()
	_check(
		int(t28_reuse_inc_profile.get("slots_scanned", -1)) == 0
			and int(t28_reuse_inc_profile.get("far_entities", -1)) == 3
			and int(t28_reuse_inc_profile.get("dirty_entities", -1)) == 1
			and int(t28_reuse_inc_profile.get("transforms_written", -1)) == 1
			and int(t28_reuse_inc_profile.get("multi_mesh_uploads", -1)) == 1
			and t28_reuse_aabb_after.size.z > t28_reuse_aabb_before.size.z + 0.01,
		"T28: recycled slot dense index updates the new owner and expands conservative bounds"
	)
	t28_reuse.free()

	# Membership transitions: entering far band, leaving far band beyond the
	# upper radius, and moving into the active bubble.
	var t28_trans := BubbleLODManager.new()
	root.add_child(t28_trans)
	t28_trans.activate_radius = 150.0
	t28_trans.deactivate_radius = 180.0
	t28_trans.spawn_budget_per_frame = 16
	t28_trans.far_visual_radius = 450.0
	t28_trans.pool_allow_grow = true
	t28_trans.register_archetype("t28_trans", load("res://Wanderer.tscn") as PackedScene, 2)
	t28_trans.connect("entity_activated", Callable(self, "_on_activated"))
	var t28_trans_enter := int(t28_trans.spawn("t28_trans", Vector3(600.0, 0.0, 0.0), 0.0))
	t28_trans.debug_set_focus(Vector3.ZERO)
	t28_trans.debug_force_tick(1.0 / 30.0)
	var t28_enter_initially_out := int(t28_trans.debug_stats().get("far_visual", -1)) == 0
	t28_trans.set_profiling_enabled(true)
	t28_trans.set_entity_velocity(t28_trans_enter, Vector3(-1500.0, 0.0, 0.0))
	var t28_enter_full_seen := false
	for _i in 4:
		t28_trans.debug_force_tick(1.0 / 30.0)
		var p: Dictionary = t28_trans.get_stage_profile()
		if int(t28_trans.debug_stats().get("far_visual", -1)) == 1 and int(p.get("slots_scanned", -1)) > 0:
			t28_enter_full_seen = true
	_check(
		t28_trans_enter != 0 and t28_enter_initially_out and t28_enter_full_seen,
		"T28: moving frozen entity entering far band triggers full membership rebuild"
	)
	t28_trans.set_entity_velocity(t28_trans_enter, Vector3(4500.0, 0.0, 0.0))
	t28_trans.debug_force_tick(1.0 / 30.0)
	var t28_leave_profile: Dictionary = t28_trans.get_stage_profile()
	var t28_trans_far := t28_trans.get_node_or_null("FarVisual_t28_trans") as MultiMeshInstance3D
	_check(
		int(t28_trans.debug_stats().get("far_visual", -1)) == 0
			and int(t28_leave_profile.get("slots_scanned", -1)) > 0
			and int(t28_leave_profile.get("far_layers", -1)) == 0
			and t28_trans_far != null and not t28_trans_far.visible,
		"T28: moving far entity leaving beyond far_visual_radius rebuilds membership and hides layer"
	)
	t28_trans.set_entity_velocity(t28_trans_enter, Vector3.ZERO)
	var t28_trans_active := int(t28_trans.spawn("t28_trans", Vector3(300.0, 0.0, 0.0), 0.0))
	t28_trans.debug_set_focus(Vector3.ZERO)
	t28_trans.debug_force_tick(1.0 / 30.0)
	var t28_trans_was_far := int(t28_trans.debug_stats().get("far_visual", -1)) == 1
	t28_trans.set_entity_velocity(t28_trans_active, Vector3(-3000.0, 0.0, 0.0))
	t28_trans.debug_force_tick(1.0 / 30.0)
	t28_trans.debug_force_tick(1.0 / 30.0)
	_check(
		t28_trans_active != 0 and t28_trans_was_far
			and t28_trans.get_state(t28_trans_active).get("state", "") == "active"
			and int(t28_trans.debug_stats().get("active", -1)) == 1
			and int(t28_trans.debug_stats().get("far_visual", -1)) == 0 and _captured_node != null,
		"T28: moving frozen entity into active bubble transitions to active node and leaves far band"
	)
	t28_trans.free()

	# Focus changes, focus loss/restoration, radius changes and hide-once behavior.
	var t28_focus := BubbleLODManager.new()
	root.add_child(t28_focus)
	t28_focus.activate_radius = 150.0
	t28_focus.deactivate_radius = 180.0
	t28_focus.spawn_budget_per_frame = 16
	t28_focus.far_visual_radius = 450.0
	t28_focus.pool_allow_grow = false
	t28_focus.register_archetype("t28_focus", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_focus_handle := int(t28_focus.spawn("t28_focus", Vector3(300.0, 0.0, 0.0), 0.0))
	t28_focus.debug_set_focus(Vector3.ZERO)
	t28_focus.debug_force_tick(1.0 / 30.0)
	t28_focus.set_profiling_enabled(true)
	t28_focus.debug_set_focus(Vector3(100.0, 0.0, 0.0))
	t28_focus.debug_force_tick(1.0 / 30.0)
	var t28_focus_change_profile: Dictionary = t28_focus.get_stage_profile()
	_check(
		t28_focus_handle != 0
			and int(t28_focus_change_profile.get("slots_scanned", -1)) > 0
			and int(t28_focus_change_profile.get("dirty_entities", -1)) == 1
			and int(t28_focus_change_profile.get("transforms_written", -1)) == 1
			and int(t28_focus_change_profile.get("multi_mesh_uploads", -1)) == 1
			and int(t28_focus.debug_stats().get("far_visual", -1)) == 1,
		"T28: focus change forces full far rebuild even when no entity moved"
	)
	t28_focus.debug_set_focus(Vector3(5000.0, 0.0, 0.0))
	t28_focus.debug_force_tick(1.0 / 30.0)
	var t28_focus_far := t28_focus.get_node_or_null("FarVisual_t28_focus") as MultiMeshInstance3D
	var t28_focus_empty_profile: Dictionary = t28_focus.get_stage_profile()
	_check(
		int(t28_focus.debug_stats().get("far_visual", -1)) == 0
			and int(t28_focus_empty_profile.get("slots_scanned", -1)) > 0
			and int(t28_focus_empty_profile.get("far_layers", -1)) == 0
			and t28_focus_far != null and not t28_focus_far.visible,
		"T28: focus moving away hides empty far layer through full rebuild"
	)
	# Radius disable/enable and repeated disabled ticks hide only once.
	t28_focus.debug_set_focus(Vector3.ZERO)
	t28_focus.debug_force_tick(1.0 / 30.0)
	var t28_focus_enabled_far := int(t28_focus.debug_stats().get("far_visual", -1)) == 1
	t28_focus.set_profiling_enabled(true)
	t28_focus.far_visual_radius = 0.0
	var t28_disable_hidden := t28_focus_far != null and not t28_focus_far.visible
	var t28_disable_stats_zero := int(t28_focus.debug_stats().get("far_visual", -1)) == 0
	t28_focus.debug_force_tick(1.0 / 30.0)
	var t28_disabled_first: Dictionary = t28_focus.get_stage_profile()
	t28_focus.debug_force_tick(1.0 / 30.0)
	var t28_disabled_second: Dictionary = t28_focus.get_stage_profile()
	_check(
		t28_focus_enabled_far and t28_disable_hidden and t28_disable_stats_zero
			and int(t28_disabled_first.get("slots_scanned", -1)) == 0
			and int(t28_disabled_first.get("visibility_writes", -1)) == 0
			and int(t28_disabled_second.get("slots_scanned", -1)) == 0
			and int(t28_disabled_second.get("visibility_writes", -1)) == 0,
		"T28: disabling far radius hides immediately and repeated disabled ticks do no work"
	)
	t28_focus.far_visual_radius = 450.0
	t28_focus.debug_force_tick(1.0 / 30.0)
	var t28_reenabled_profile: Dictionary = t28_focus.get_stage_profile()
	_check(
		int(t28_focus.debug_stats().get("far_visual", -1)) == 1
			and int(t28_reenabled_profile.get("slots_scanned", -1)) > 0
			and int(t28_reenabled_profile.get("dirty_entities", -1)) == 1
			and int(t28_reenabled_profile.get("transforms_written", -1)) == 1
			and t28_focus_far != null and t28_focus_far.visible,
		"T28: re-enabling far radius triggers full rebuild and restores visibility"
	)
	# Radius membership change without activation (spawn budget 0).
	t28_focus.spawn_budget_per_frame = 0
	t28_focus.activate_radius = 350.0
	t28_focus.debug_force_tick(1.0 / 30.0)
	_check(
		int(t28_focus.debug_stats().get("far_visual", -1)) == 0
			and int(t28_focus.debug_stats().get("active", -1)) == 0,
		"T28: activate_radius increase excludes entity from far band without activation"
	)
	t28_focus.activate_radius = 150.0
	t28_focus.spawn_budget_per_frame = 16
	t28_focus.debug_force_tick(1.0 / 30.0)
	_check(
		int(t28_focus.debug_stats().get("far_visual", -1)) == 1
			and t28_focus_far != null and t28_focus_far.visible,
		"T28: restoring activate_radius rebuilds far membership"
	)
	t28_focus.free()

	# Focus loss via player_path and restoration.
	var t28_player_mgr := BubbleLODManager.new()
	root.add_child(t28_player_mgr)
	t28_player_mgr.activate_radius = 150.0
	t28_player_mgr.deactivate_radius = 180.0
	t28_player_mgr.spawn_budget_per_frame = 16
	t28_player_mgr.far_visual_radius = 450.0
	t28_player_mgr.pool_allow_grow = true
	t28_player_mgr.register_archetype("t28_player", load("res://Wanderer.tscn") as PackedScene, 1)
	t28_player_mgr.connect("entity_activated", Callable(self, "_on_activated"))
	t28_player_mgr.connect("focus_lost", Callable(self, "_on_focus_lost"))
	var t28_player := Node3D.new()
	t28_player.name = "Player"
	t28_player_mgr.add_child(t28_player)
	t28_player_mgr.player_path = NodePath("Player")
	t28_player_mgr.spawn("t28_player", Vector3(300.0, 0.0, 0.0), 0.0)
	t28_player_mgr.debug_force_tick(1.0 / 30.0)
	var t28_player_far := t28_player_mgr.get_node_or_null("FarVisual_t28_player") as MultiMeshInstance3D
	t28_player_mgr.set_profiling_enabled(true)
	t28_player_mgr.debug_force_tick(1.0 / 30.0)
	var t28_player_clean: Dictionary = t28_player_mgr.get_stage_profile()
	_focus_lost = false
	t28_player_mgr.remove_child(t28_player)
	t28_player.free()
	t28_player_mgr.debug_force_tick(1.0 / 30.0)
	var t28_focus_lost_profile: Dictionary = t28_player_mgr.get_stage_profile()
	var t28_focus_lost_ok := _focus_lost \
			and int(t28_player_mgr.debug_stats().get("far_visual", -1)) == 0 \
			and int(t28_focus_lost_profile.get("visibility_writes", -1)) == 1 \
			and int(t28_focus_lost_profile.get("visibility_changes", -1)) == 1 \
			and t28_player_far != null and not t28_player_far.visible
	t28_player_mgr.debug_force_tick(1.0 / 30.0)
	var t28_no_focus_again: Dictionary = t28_player_mgr.get_stage_profile()
	_check(
		int(t28_player_clean.get("dirty_entities", -1)) == 0 and t28_focus_lost_ok
			and int(t28_no_focus_again.get("visibility_writes", -1)) == 0
			and int(t28_no_focus_again.get("slots_scanned", -1)) == 0,
		"T28: focus loss hides far visuals once; repeated no-focus ticks do no work"
	)
	var t28_player_restored := Node3D.new()
	t28_player_restored.name = "Player"
	t28_player_mgr.add_child(t28_player_restored)
	t28_player_mgr.debug_force_tick(1.0 / 30.0)
	var t28_focus_restored_profile: Dictionary = t28_player_mgr.get_stage_profile()
	_check(
		int(t28_player_mgr.debug_stats().get("far_visual", -1)) == 1
			and int(t28_focus_restored_profile.get("slots_scanned", -1)) > 0
			and int(t28_focus_restored_profile.get("dirty_entities", -1)) == 1
			and int(t28_focus_restored_profile.get("transforms_written", -1)) == 1
			and t28_player_far != null and t28_player_far.visible,
		"T28: restoring player focus triggers full rebuild and restores far visibility"
	)
	t28_player_mgr.free()

	# External far layer deletion during a clean/static tick, and PoolRoot
	# recreation after deletion in a clean far world.
	var t28_ext := BubbleLODManager.new()
	root.add_child(t28_ext)
	t28_ext.activate_radius = 150.0
	t28_ext.deactivate_radius = 180.0
	t28_ext.spawn_budget_per_frame = 16
	t28_ext.far_visual_radius = 450.0
	t28_ext.pool_allow_grow = true
	t28_ext.register_archetype("t28_ext", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_ext.spawn("t28_ext", Vector3(300.0, 0.0, 0.0), 0.0)
	t28_ext.debug_set_focus(Vector3.ZERO)
	t28_ext.debug_force_tick(1.0 / 30.0)
	var t28_ext_first := t28_ext.get_node_or_null("FarVisual_t28_ext") as MultiMeshInstance3D
	var t28_ext_first_id: int = t28_ext_first.get_instance_id() if t28_ext_first != null else 0
	t28_ext.set_profiling_enabled(true)
	t28_ext.debug_force_tick(1.0 / 30.0)
	var t28_ext_clean: Dictionary = t28_ext.get_stage_profile()
	if t28_ext_first != null:
		t28_ext_first.free()
	t28_ext.debug_force_tick(1.0 / 30.0)
	var t28_ext_rebuilt := t28_ext.get_node_or_null("FarVisual_t28_ext") as MultiMeshInstance3D
	var t28_ext_profile: Dictionary = t28_ext.get_stage_profile()
	_check(
		t28_ext_first_id != 0 and int(t28_ext_clean.get("dirty_entities", -1)) == 0
			and t28_ext_rebuilt != null and t28_ext_rebuilt.get_instance_id() != t28_ext_first_id
			and t28_ext_rebuilt.visible
			and int(t28_ext_profile.get("slots_scanned", -1)) > 0
			and int(t28_ext_profile.get("multi_mesh_uploads", -1)) == 1
			and int(t28_ext.debug_stats().get("far_visual", -1)) == 1,
		"T28: external far layer deletion on a clean tick is detected and fully rebuilt"
	)
	# External hiding of a populated far layer on a clean tick is restored.
	var t28_ext_hide_detected := false
	if t28_ext_rebuilt != null:
		t28_ext_rebuilt.visible = false
		t28_ext.debug_force_tick(1.0 / 30.0)
		var t28_ext_hide_profile: Dictionary = t28_ext.get_stage_profile()
		t28_ext_hide_detected = t28_ext_rebuilt.visible \
				and int(t28_ext_hide_profile.get("slots_scanned", -1)) > 0 \
				and int(t28_ext_hide_profile.get("visibility_changes", -1)) == 1 \
				and int(t28_ext.debug_stats().get("far_visual", -1)) == 1
	_check(t28_ext_hide_detected, "T28: external hiding of a populated far layer on a clean tick is restored")
	# Empty far membership hides once; external un-hiding of the hidden layer is
	# still detected and hidden again on a clean tick.
	t28_ext.debug_set_focus(Vector3(5000.0, 0.0, 0.0))
	t28_ext.debug_force_tick(1.0 / 30.0)
	var t28_ext_empty_clean := t28_ext_rebuilt != null and not t28_ext_rebuilt.visible \
			and int(t28_ext.debug_stats().get("far_visual", -1)) == 0
	if t28_ext_rebuilt != null:
		t28_ext_rebuilt.visible = true
	t28_ext.debug_force_tick(1.0 / 30.0)
	var t28_ext_empty_profile: Dictionary = t28_ext.get_stage_profile()
	_check(
		t28_ext_empty_clean and t28_ext_rebuilt != null and not t28_ext_rebuilt.visible
			and int(t28_ext_empty_profile.get("visibility_changes", -1)) == 1
			and int(t28_ext_empty_profile.get("visibility_writes", -1)) == 1
			and int(t28_ext_empty_profile.get("far_entities", -1)) == 0,
		"T28: external un-hiding of an empty hidden far layer is detected and hidden again"
	)
	t28_ext.free()

	var t28_pool := BubbleLODManager.new()
	root.add_child(t28_pool)
	t28_pool.activate_radius = 150.0
	t28_pool.deactivate_radius = 180.0
	t28_pool.spawn_budget_per_frame = 16
	t28_pool.far_visual_radius = 450.0
	t28_pool.pool_allow_grow = true
	t28_pool.register_archetype("t28_pool", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_pool.spawn("t28_pool", Vector3(300.0, 0.0, 0.0), 0.0)
	t28_pool.debug_set_focus(Vector3.ZERO)
	t28_pool.debug_force_tick(1.0 / 30.0)
	t28_pool.set_profiling_enabled(true)
	t28_pool.debug_force_tick(1.0 / 30.0)
	var t28_pool_root_initial := t28_pool.get_node_or_null("PoolRoot")
	if t28_pool_root_initial != null:
		t28_pool_root_initial.free()
	t28_pool.debug_force_tick(1.0 / 30.0)
	var t28_pool_clean_after_free: Dictionary = t28_pool.get_stage_profile()
	var t28_pool_clean_ok := int(t28_pool_clean_after_free.get("dirty_entities", -1)) == 0 \
			and int(t28_pool.debug_stats().get("far_visual", -1)) == 1 \
			and t28_pool.get_node_or_null("PoolRoot") == null
	t28_pool.spawn("t28_pool", Vector3(40.0, 0.0, 0.0), 0.0)
	t28_pool.debug_force_tick(1.0 / 30.0)
	var t28_pool_active_ok := int(t28_pool.debug_stats().get("active", -1)) == 1
	t28_pool.debug_set_focus(Vector3(1000.0, 0.0, 0.0))
	t28_pool.debug_force_tick(1.0 / 30.0)
	_check(
		t28_pool_clean_ok and t28_pool_active_ok
			and int(t28_pool.debug_stats().get("active", -1)) == 0
			and t28_pool.get_node_or_null("PoolRoot") != null
			and _pool_free(t28_pool, &"t28_pool") >= 1,
		"T28: clean far tick survives PoolRoot deletion; deactivation recreates PoolRoot and parks node"
	)
	t28_pool.free()

	# Load/clear replaces runtime membership/moving tracking; loaded velocity is
	# rebuilt from snapshot data and drives incremental updates on later ticks.
	var t28_load_src := BubbleLODManager.new()
	root.add_child(t28_load_src)
	t28_load_src.activate_radius = 150.0
	t28_load_src.deactivate_radius = 180.0
	t28_load_src.spawn_budget_per_frame = 16
	t28_load_src.far_visual_radius = 450.0
	t28_load_src.pool_allow_grow = false
	t28_load_src.register_archetype("t28_load", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_load_handle := int(t28_load_src.spawn("t28_load", Vector3(300.0, 0.0, 0.0), 0.0))
	t28_load_src.set_entity_velocity(t28_load_handle, Vector3(3.0, 0.0, 0.0))
	var t28_load_path := "user://bubble_lod_t28_dirty.bin"
	var t28_save_ok := t28_load_src.save_world(t28_load_path) == OK
	t28_load_src.free()

	var t28_load_dst := BubbleLODManager.new()
	root.add_child(t28_load_dst)
	t28_load_dst.activate_radius = 150.0
	t28_load_dst.deactivate_radius = 180.0
	t28_load_dst.spawn_budget_per_frame = 16
	t28_load_dst.far_visual_radius = 450.0
	t28_load_dst.pool_allow_grow = false
	t28_load_dst.register_archetype("t28_load", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_load_dst.spawn("t28_load", Vector3(-300.0, 0.0, 0.0), 0.0)
	t28_load_dst.debug_set_focus(Vector3.ZERO)
	t28_load_dst.debug_force_tick(1.0 / 30.0)
	var t28_load_ok := t28_load_dst.load_world(t28_load_path) == OK
	t28_load_dst.set_profiling_enabled(true)
	t28_load_dst.debug_set_focus(Vector3.ZERO)
	t28_load_dst.debug_force_tick(1.0 / 30.0)
	var t28_load_profile: Dictionary = t28_load_dst.get_stage_profile()
	var t28_load_far := t28_load_dst.get_node_or_null("FarVisual_t28_load") as MultiMeshInstance3D
	var t28_load_aabb: AABB = t28_load_far.multimesh.get_custom_aabb() if t28_load_far != null else AABB()
	var t28_load_pos_ok := _point_in_aabb(t28_load_aabb, Vector3(300.1, 0.0, 0.0), 0.05) \
			and not _point_in_aabb(t28_load_aabb, Vector3(-300.0, 0.0, 0.0), 0.05)
	t28_load_dst.debug_force_tick(1.0 / 30.0)
	var t28_load_inc: Dictionary = t28_load_dst.get_stage_profile()
	_check(
		t28_save_ok and t28_load_ok and t28_load_far != null
			and int(t28_load_profile.get("slots_scanned", -1)) > 0
			and int(t28_load_profile.get("far_entities", -1)) == 1
			and int(t28_load_profile.get("dirty_entities", -1)) == 1
			and int(t28_load_profile.get("transforms_written", -1)) == 1
			and t28_load_pos_ok,
		"T28: load_world resets runtime membership and rebuilds far visuals from loaded state"
	)
	_check(
		int(t28_load_inc.get("slots_scanned", -1)) == 0
			and int(t28_load_inc.get("far_entities", -1)) == 1
			and int(t28_load_inc.get("dirty_entities", -1)) == 1
			and int(t28_load_inc.get("transforms_written", -1)) == 1
			and int(t28_load_inc.get("multi_mesh_uploads", -1)) == 1,
		"T28: loaded frozen velocity is rebuilt into moving tracking and updates incrementally"
	)
	t28_load_dst.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(t28_load_path))

	# Load/clear runtime reset must hide layers based on real node visibility
	# even when a lifecycle release hook re-shows a far layer between
	# hide_far_visuals() and reset_far_runtime_tracking(). A subsequent
	# no-resolvable-focus tick must also recover an externally re-shown layer
	# without calling set_visible() again on hidden layers.
	var t28_clear := BubbleLODManager.new()
	root.add_child(t28_clear)
	t28_clear.activate_radius = 150.0
	t28_clear.deactivate_radius = 180.0
	t28_clear.spawn_budget_per_frame = 16
	t28_clear.far_visual_radius = 450.0
	t28_clear.pool_allow_grow = true
	t28_clear.register_archetype("t28_clear_probe", load("res://test/far_visibility_probe.tscn") as PackedScene, 0)
	t28_clear.connect("entity_activated", Callable(self, "_on_activated"))
	var t28_clear_player := Node3D.new()
	t28_clear_player.name = "Player"
	t28_clear.add_child(t28_clear_player)
	t28_clear.player_path = NodePath("Player")
	t28_clear.spawn("t28_clear_probe", Vector3(50.0, 0.0, 0.0), 0.0)
	t28_clear.spawn("t28_clear_probe", Vector3(300.0, 0.0, 0.0), 0.0)
	_captured_node = null
	t28_clear.debug_force_tick(1.0 / 30.0)
	var t28_clear_far := t28_clear.get_node_or_null("FarVisual_t28_clear_probe") as MultiMeshInstance3D
	var t28_clear_active_ready := _captured_node != null and t28_clear_far != null and t28_clear_far.visible
	if _captured_node != null:
		_captured_node.set("reveal_far_visuals_on_reset", true)
	var t28_clear_path := "user://bubble_lod_t28_clear.bin"
	var t28_clear_save_ok := t28_clear.save_world(t28_clear_path) == OK
	var t28_clear_load_ok := t28_clear.load_world(t28_clear_path) == OK
	var t28_clear_hidden_after_load := t28_clear_far != null and not t28_clear_far.visible \
		and int(t28_clear.debug_stats().get("far_visual", -1)) == 0
	t28_clear.remove_child(t28_clear_player)
	t28_clear_player.free()
	t28_clear.set_profiling_enabled(true)
	if t28_clear_far != null:
		t28_clear_far.visible = true
	t28_clear.debug_force_tick(1.0 / 30.0)
	var t28_clear_nofocus_profile: Dictionary = t28_clear.get_stage_profile()
	var t28_clear_hidden_nofocus := t28_clear_far != null and not t28_clear_far.visible
	t28_clear.debug_force_tick(1.0 / 30.0)
	var t28_clear_repeat_profile: Dictionary = t28_clear.get_stage_profile()
	_check(
		t28_clear_active_ready and t28_clear_save_ok and t28_clear_load_ok
			and t28_clear_hidden_after_load and t28_clear_hidden_nofocus
			and int(t28_clear_nofocus_profile.get("visibility_writes", -1)) == 1
			and int(t28_clear_nofocus_profile.get("visibility_changes", -1)) == 1
			and int(t28_clear_nofocus_profile.get("slots_scanned", -1)) == 0
			and int(t28_clear_repeat_profile.get("visibility_writes", -1)) == 0
			and int(t28_clear_repeat_profile.get("visibility_changes", -1)) == 0
			and int(t28_clear_repeat_profile.get("slots_scanned", -1)) == 0
			and int(t28_clear.debug_stats().get("far_visual", -1)) == 0,
		"T28: load reset and no-focus ticks reconcile stale far visibility without repeated hidden-layer calls"
	)
	t28_clear.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(t28_clear_path))

	# Non-finite positions, yaws, velocities and focus must have consistent
	# invalid semantics across activation, full rebuild, incremental scan and
	# debug invariant validation: never in the far band, never poisoning the
	# transform buffer, and never causing a permanent full-rebuild loop.
	var t28_nan := BubbleLODManager.new()
	root.add_child(t28_nan)
	t28_nan.activate_radius = 150.0
	t28_nan.deactivate_radius = 180.0
	t28_nan.spawn_budget_per_frame = 16
	t28_nan.far_visual_radius = 450.0
	t28_nan.pool_allow_grow = false
	t28_nan.register_archetype("t28_nan", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_nan_finite := int(t28_nan.spawn("t28_nan", Vector3(300.0, 0.0, 0.0), 0.0))
	t28_nan.spawn("t28_nan", Vector3(NAN, 0.0, 0.0), 0.0)
	t28_nan.spawn("t28_nan", Vector3(0.0, 0.0, -300.0), NAN)
	var t28_nan_vel := int(t28_nan.spawn("t28_nan", Vector3(0.0, 0.0, 300.0), 0.0))
	t28_nan.set_entity_velocity(t28_nan_vel, Vector3(0.0, NAN, 0.0))
	t28_nan.debug_set_focus(Vector3.ZERO)
	t28_nan.set_profiling_enabled(true)
	t28_nan.debug_force_tick(1.0 / 30.0)
	var t28_nan_first: Dictionary = t28_nan.get_stage_profile()
	var t28_nan_far_node := t28_nan.get_node_or_null("FarVisual_t28_nan") as MultiMeshInstance3D
	var t28_nan_mm: MultiMesh = t28_nan_far_node.multimesh if t28_nan_far_node != null else null
	var t28_nan_buffer_finite := t28_nan_mm != null and t28_nan_mm.visible_instance_count == 1
	if t28_nan_buffer_finite:
		var t28_nan_buf: PackedFloat32Array = t28_nan_mm.get_buffer()
		if t28_nan_buf.size() != 12:
			t28_nan_buffer_finite = false
		else:
			for value in t28_nan_buf:
				if is_nan(float(value)) or is_inf(float(value)):
					t28_nan_buffer_finite = false
					break
	t28_nan.debug_force_tick(1.0 / 30.0)
	var t28_nan_clean: Dictionary = t28_nan.get_stage_profile()
	t28_nan.set_entity_velocity(t28_nan_finite, Vector3(3.0, 0.0, 0.0))
	t28_nan.debug_force_tick(1.0 / 30.0)
	var t28_nan_incremental: Dictionary = t28_nan.get_stage_profile()
	_check(
		t28_nan_finite != 0 and t28_nan_vel != 0
			and int(t28_nan_first.get("slots_scanned", -1)) > 0
			and int(t28_nan_first.get("far_entities", -1)) == 1
			and int(t28_nan_first.get("dirty_entities", -1)) == 1
			and int(t28_nan_first.get("transforms_written", -1)) == 1
			and int(t28_nan_first.get("multi_mesh_uploads", -1)) == 1
			and int(t28_nan.debug_stats().get("far_visual", -1)) == 1
			and t28_nan_buffer_finite
			and int(t28_nan_clean.get("slots_scanned", -1)) == 0
			and int(t28_nan_clean.get("dirty_entities", -1)) == 0
			and int(t28_nan_clean.get("transforms_written", -1)) == 0
			and int(t28_nan_clean.get("multi_mesh_uploads", -1)) == 0
			and int(t28_nan_clean.get("aabb_updates", -1)) == 0
			and int(t28_nan_incremental.get("slots_scanned", -1)) == 0
			and int(t28_nan_incremental.get("far_entities", -1)) == 1
			and int(t28_nan_incremental.get("dirty_entities", -1)) == 1
			and int(t28_nan_incremental.get("transforms_written", -1)) == 1
			and int(t28_nan_incremental.get("multi_mesh_uploads", -1)) == 1
			and int(t28_nan.debug_stats().get("far_visual", -1)) == 1,
		"T28: non-finite positions/yaw/velocity stay out of far membership without rebuild loops"
	)
	t28_nan.debug_set_focus(Vector3(NAN, 0.0, 0.0))
	t28_nan.debug_force_tick(1.0 / 30.0)
	var t28_nan_focus_first: Dictionary = t28_nan.get_stage_profile()
	var t28_nan_hidden_on_nan_focus := t28_nan_far_node != null and not t28_nan_far_node.visible
	var t28_nan_focus_stats_zero := int(t28_nan.debug_stats().get("far_visual", -1)) == 0
	t28_nan.debug_force_tick(1.0 / 30.0)
	var t28_nan_focus_second: Dictionary = t28_nan.get_stage_profile()
	t28_nan.debug_set_focus(Vector3.ZERO)
	t28_nan.debug_force_tick(1.0 / 30.0)
	var t28_nan_focus_restored: Dictionary = t28_nan.get_stage_profile()
	_check(
		t28_nan_hidden_on_nan_focus
			and int(t28_nan_focus_first.get("slots_scanned", -1)) == 0
			and int(t28_nan_focus_first.get("visibility_changes", -1)) == 1
			and t28_nan_focus_stats_zero
			and int(t28_nan_focus_second.get("slots_scanned", -1)) == 0
			and int(t28_nan_focus_second.get("visibility_writes", -1)) == 0
			and int(t28_nan_focus_second.get("visibility_changes", -1)) == 0
			and int(t28_nan_focus_restored.get("slots_scanned", -1)) > 0
			and int(t28_nan_focus_restored.get("far_entities", -1)) == 1
			and int(t28_nan_focus_restored.get("transforms_written", -1)) == 1
			and int(t28_nan.debug_stats().get("far_visual", -1)) == 1
			and t28_nan_far_node != null and t28_nan_far_node.visible,
		"T28: non-finite focus behaves as unresolvable (hides once, no rebuild loop, finite focus recovers)"
	)
	t28_nan.free()

	# Signal-driven mutations and active-node teleports during activation /
	# deactivation callbacks must invalidate through the correct path.
	var t28_sig := BubbleLODManager.new()
	root.add_child(t28_sig)
	t28_sig.activate_radius = 10.0
	t28_sig.deactivate_radius = 20.0
	t28_sig.spawn_budget_per_frame = 16
	t28_sig.far_visual_radius = 450.0
	t28_sig.pool_allow_grow = true
	t28_sig.register_archetype("dirty", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_sig.connect("entity_activated", Callable(self, "_t28_on_activated"))
	t28_sig.connect("entity_deactivated", Callable(self, "_t28_on_deactivated"))
	_t28_mgr = t28_sig
	_t28_mode = "teleport"
	_t28_vec = Vector3(300.0, 0.0, 0.0)
	t28_sig.spawn("dirty", Vector3.ZERO, 0.0)
	t28_sig.debug_set_focus(Vector3.ZERO)
	t28_sig.debug_force_tick(1.0 / 30.0)
	var t28_sig_active_teleported: bool = _captured_node != null and _captured_node.global_position.distance_to(_t28_vec) < 0.01
	t28_sig.set_profiling_enabled(true)
	t28_sig.debug_set_focus(Vector3(40.0, 0.0, 0.0))
	t28_sig.debug_force_tick(1.0 / 30.0)
	var t28_sig_teleport_profile: Dictionary = t28_sig.get_stage_profile()
	var t28_sig_far := t28_sig.get_node_or_null("FarVisual_dirty") as MultiMeshInstance3D
	var t28_sig_aabb: AABB = t28_sig_far.multimesh.get_custom_aabb() if t28_sig_far != null else AABB()
	_check(
		t28_sig_active_teleported
			and int(t28_sig.debug_stats().get("active", -1)) == 0
			and int(t28_sig.debug_stats().get("far_visual", -1)) == 1
			and int(t28_sig_teleport_profile.get("slots_scanned", -1)) > 0
			and int(t28_sig_teleport_profile.get("multi_mesh_uploads", -1)) == 1
			and t28_sig_far != null and _point_in_aabb(t28_sig_aabb, Vector3(300.0, 0.0, 0.0), 0.1),
		"T28: active-node teleport in entity_activated callback is captured on deactivation/full rebuild"
	)
	# Signal-driven spawn during deactivation at new focus (1000): spawned
	# position 800 is inside the far band relative to the new focus.
	_t28_mode = "spawn"
	_t28_vec = Vector3(800.0, 0.0, 0.0)
	_t28_spawned_handle = -1
	var t28_sig_hold := int(t28_sig.spawn("dirty", Vector3(40.0, 0.0, 0.0), 0.0))
	t28_sig.debug_set_focus(Vector3(40.0, 0.0, 0.0))
	t28_sig.debug_force_tick(1.0 / 30.0)
	t28_sig.set_profiling_enabled(true)
	t28_sig.debug_set_focus(Vector3(1000.0, 0.0, 0.0))
	t28_sig.debug_force_tick(1.0 / 30.0)
	var t28_sig_spawn_profile: Dictionary = t28_sig.get_stage_profile()
	var t28_sig_spawn_node := t28_sig.get_node_or_null("FarVisual_dirty") as MultiMeshInstance3D
	var t28_sig_spawn_aabb: AABB = t28_sig_spawn_node.multimesh.get_custom_aabb() if t28_sig_spawn_node != null else AABB()
	_check(
		t28_sig_hold != 0 and _t28_spawned_handle > 0
			and t28_sig.get_state(_t28_spawned_handle).get("state", "") == "frozen"
			and int(t28_sig.debug_stats().get("far_visual", -1)) == 1
			and int(t28_sig_spawn_profile.get("slots_scanned", -1)) > 0
			and int(t28_sig_spawn_profile.get("dirty_entities", -1)) == 1
			and _point_in_aabb(t28_sig_spawn_aabb, Vector3(800.0, 0.0, 0.0), 0.1),
		"T28: signal-driven spawn during deactivation invalidates far membership/collects new far entity"
	)
	# Signal-driven set_entity_velocity on another far entity: moving tracking
	# update must apply on the next tick even though the position did not change
	# during the deactivation tick itself.
	_t28_mode = ""
	t28_sig.free()
	var t28_sig_v := BubbleLODManager.new()
	root.add_child(t28_sig_v)
	t28_sig_v.activate_radius = 10.0
	t28_sig_v.deactivate_radius = 20.0
	t28_sig_v.spawn_budget_per_frame = 16
	t28_sig_v.far_visual_radius = 450.0
	t28_sig_v.pool_allow_grow = true
	t28_sig_v.register_archetype("dirty", load("res://Wanderer.tscn") as PackedScene, 0)
	t28_sig_v.connect("entity_activated", Callable(self, "_t28_on_activated"))
	t28_sig_v.connect("entity_deactivated", Callable(self, "_t28_on_deactivated"))
	_t28_mgr = t28_sig_v
	var t28_sig_v_moving := int(t28_sig_v.spawn("dirty", Vector3(400.0, 0.0, 0.0), 0.0))
	var t28_sig_v_hold := int(t28_sig_v.spawn("dirty", Vector3(0.0, 0.0, 0.0), 0.0))
	t28_sig_v.debug_set_focus(Vector3.ZERO)
	t28_sig_v.debug_force_tick(1.0 / 30.0)
	var t28_sig_v_far := t28_sig_v.get_node_or_null("FarVisual_dirty") as MultiMeshInstance3D
	var t28_sig_v_aabb: AABB = t28_sig_v_far.multimesh.get_custom_aabb() if t28_sig_v_far != null else AABB()
	_t28_mode = "velocity"
	_t28_vec = Vector3(3.0, 0.0, 0.0)
	_t28_velocity_handle = t28_sig_v_moving
	t28_sig_v.set_profiling_enabled(true)
	t28_sig_v.debug_set_focus(Vector3(50.0, 0.0, 0.0))
	t28_sig_v.debug_force_tick(1.0 / 30.0)
	var t28_sig_v_deact_profile: Dictionary = t28_sig_v.get_stage_profile()
	t28_sig_v.debug_force_tick(1.0 / 30.0)
	var t28_sig_v_inc_profile: Dictionary = t28_sig_v.get_stage_profile()
	var t28_sig_v_aabb_after: AABB = t28_sig_v_far.multimesh.get_custom_aabb()
	_check(
		t28_sig_v_moving != 0 and t28_sig_v_hold != 0
			and int(t28_sig_v_deact_profile.get("slots_scanned", -1)) > 0
			and int(t28_sig_v_inc_profile.get("slots_scanned", -1)) == 0
			and int(t28_sig_v_inc_profile.get("dirty_entities", -1)) == 1
			and int(t28_sig_v_inc_profile.get("transforms_written", -1)) == 1
			and int(t28_sig_v_inc_profile.get("multi_mesh_uploads", -1)) == 1
			and t28_sig_v_aabb_after.size.x > t28_sig_v_aabb.size.x + 0.01,
		"T28: signal-driven velocity change is tracked and drives next-tick incremental dirty update"
	)
	_t28_mode = ""
	_t28_mgr = null
	t28_sig_v.free()

	# Pool-exhausted callback during the post-integration activation pass can
	# clear a tracked moving frozen far member's velocity via the public API.
	# The moved transform must still be consumed this tick, zero-velocity
	# entries must retire through moving-list compaction with valid inverse
	# indices, removals after compaction/slot reuse must stay consistent, and
	# clean ticks must return to zero far work.
	var t28_poolz := BubbleLODManager.new()
	root.add_child(t28_poolz)
	t28_poolz.activate_radius = 100.0
	t28_poolz.deactivate_radius = 100.0
	t28_poolz.spawn_budget_per_frame = 16
	t28_poolz.far_visual_radius = 450.0
	t28_poolz.pool_allow_grow = false
	t28_poolz.register_archetype("dirty_pool", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_poolz_m1 := int(t28_poolz.spawn("dirty_pool", Vector3(300.0, 0.0, 0.0), 0.0))
	var t28_poolz_m2 := int(t28_poolz.spawn("dirty_pool", Vector3(320.0, 0.0, 0.0), 0.0))
	var t28_poolz_m3 := int(t28_poolz.spawn("dirty_pool", Vector3(340.0, 0.0, 0.0), 0.0))
	var t28_poolz_near := int(t28_poolz.spawn("dirty_pool", Vector3(50.0, 0.0, 0.0), 0.0))
	t28_poolz.debug_set_focus(Vector3.ZERO)
	t28_poolz.debug_force_tick(1.0 / 30.0)
	var t28_poolz_setup_ok := t28_poolz_m1 != 0 and t28_poolz_m2 != 0 and t28_poolz_m3 != 0 \
			and t28_poolz_near != 0 and int(t28_poolz.debug_stats().get("far_visual", -1)) == 3
	_t28_mgr = t28_poolz
	_t28_pool_exhausted_seen = false
	_t28_pool_zero_handle = t28_poolz_m1
	t28_poolz.connect("pool_exhausted", Callable(self, "_t28_on_pool_exhausted"))
	t28_poolz.set_entity_velocity(t28_poolz_m1, Vector3(3.0, 0.0, 0.0))
	t28_poolz.set_entity_velocity(t28_poolz_m2, Vector3(3.0, 0.0, 0.0))
	t28_poolz.set_entity_velocity(t28_poolz_m3, Vector3(3.0, 0.0, 0.0))
	t28_poolz.set_profiling_enabled(true)
	t28_poolz.debug_force_tick(1.0 / 30.0)
	var t28_poolz_node := t28_poolz.get_node_or_null("FarVisual_dirty_pool") as MultiMeshInstance3D
	var t28_poolz_mm: MultiMesh = t28_poolz_node.multimesh if t28_poolz_node != null else null
	var t28_poolz_p1: Dictionary = t28_poolz.get_stage_profile()
	var t28_poolz_pos1: Vector3 = t28_poolz.get_state(t28_poolz_m1).get("position", Vector3.ZERO)
	var t28_poolz_pos2: Vector3 = t28_poolz.get_state(t28_poolz_m2).get("position", Vector3.ZERO)
	var t28_poolz_pos3: Vector3 = t28_poolz.get_state(t28_poolz_m3).get("position", Vector3.ZERO)
	var t28_poolz_aabb1: AABB = t28_poolz_mm.get_custom_aabb() if t28_poolz_mm != null else AABB()
	_check(
		t28_poolz_setup_ok and _t28_pool_exhausted_seen and t28_poolz_mm != null
			and t28_poolz_pos1.distance_to(Vector3(300.1, 0.0, 0.0)) < 0.01
			and t28_poolz.get_state(t28_poolz_m1).get("velocity", Vector3.ONE).length() < 0.0001
			and int(t28_poolz_p1.get("slots_scanned", -1)) == 0
			and int(t28_poolz_p1.get("dirty_entities", -1)) == 3
			and int(t28_poolz_p1.get("transforms_written", -1)) == 3
			and int(t28_poolz_p1.get("multi_mesh_uploads", -1)) == 1
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos1)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos2)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos3)
			and _point_in_aabb(t28_poolz_aabb1, t28_poolz_pos1, 0.05)
			and int(t28_poolz.debug_stats().get("far_visual", -1)) == 3,
		"T28: pool_exhausted velocity clear still consumes moved slot and retires zero-velocity entry"
	)
	_t28_pool_zero_handle = 0
	t28_poolz.debug_force_tick(1.0 / 30.0)
	var t28_poolz_p2: Dictionary = t28_poolz.get_stage_profile()
	var t28_poolz_pos2b: Vector3 = t28_poolz.get_state(t28_poolz_m2).get("position", Vector3.ZERO)
	var t28_poolz_pos3b: Vector3 = t28_poolz.get_state(t28_poolz_m3).get("position", Vector3.ZERO)
	_check(
		int(t28_poolz_p2.get("slots_scanned", -1)) == 0
			and int(t28_poolz_p2.get("dirty_entities", -1)) == 2
			and int(t28_poolz_p2.get("transforms_written", -1)) == 2
			and int(t28_poolz_p2.get("multi_mesh_uploads", -1)) == 1
			and t28_poolz_mm != null
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos1)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos2b)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos3b)
			and int(t28_poolz.debug_stats().get("far_visual", -1)) == 3,
		"T28: retained moving entries after compaction keep valid inverse indices"
	)
	# Removing the compacted middle entry outside the tick uses swap-remove on
	# the updated inverse index and must only update the remaining slot.
	t28_poolz.set_entity_velocity(t28_poolz_m2, Vector3.ZERO)
	t28_poolz.debug_force_tick(1.0 / 30.0)
	var t28_poolz_p3: Dictionary = t28_poolz.get_stage_profile()
	var t28_poolz_pos2c: Vector3 = t28_poolz.get_state(t28_poolz_m2).get("position", Vector3.ZERO)
	var t28_poolz_pos3c: Vector3 = t28_poolz.get_state(t28_poolz_m3).get("position", Vector3.ZERO)
	_check(
		int(t28_poolz_p3.get("slots_scanned", -1)) == 0
			and int(t28_poolz_p3.get("dirty_entities", -1)) == 1
			and int(t28_poolz_p3.get("transforms_written", -1)) == 1
			and int(t28_poolz_p3.get("multi_mesh_uploads", -1)) == 1
			and t28_poolz_mm != null
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos1)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos2c)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos3c)
			and int(t28_poolz.debug_stats().get("far_visual", -1)) == 3,
		"T28: moving-list removal after compaction updates inverse index and leaves retained update intact"
	)
	# Despawn/free the slot, reuse it for a new far entity, and verify full
	# rebuild plus slot recycling consistency.
	var t28_poolz_m2_index := t28_poolz_m2 & 0xFFFFFFFF
	t28_poolz.despawn(t28_poolz_m2)
	var t28_poolz_repl := int(t28_poolz.spawn("dirty_pool", Vector3(280.0, 0.0, 0.0), 0.0))
	t28_poolz.set_entity_velocity(t28_poolz_repl, Vector3(0.0, 0.0, 3.0))
	t28_poolz.debug_force_tick(1.0 / 30.0)
	var t28_poolz_p4: Dictionary = t28_poolz.get_stage_profile()
	var t28_poolz_pos3d: Vector3 = t28_poolz.get_state(t28_poolz_m3).get("position", Vector3.ZERO)
	var t28_poolz_posr: Vector3 = t28_poolz.get_state(t28_poolz_repl).get("position", Vector3.ZERO)
	_check(
		t28_poolz_repl != 0 and (t28_poolz_repl & 0xFFFFFFFF) == t28_poolz_m2_index
			and int(t28_poolz_p4.get("slots_scanned", -1)) > 0
			and int(t28_poolz_p4.get("far_entities", -1)) == 3
			and int(t28_poolz_p4.get("dirty_entities", -1)) == 3
			and int(t28_poolz_p4.get("transforms_written", -1)) == 3
			and int(t28_poolz_p4.get("multi_mesh_uploads", -1)) == 1
			and t28_poolz_mm != null
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos1)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos3d)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_posr)
			and not _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos2c),
		"T28: slot reuse after moving-list compaction/full rebuild updates all far transforms cleanly"
	)
	# Repeated removals of the remaining moving slots, then a clean tick.
	t28_poolz.set_entity_velocity(t28_poolz_m3, Vector3.ZERO)
	t28_poolz.set_entity_velocity(t28_poolz_repl, Vector3.ZERO)
	t28_poolz.debug_force_tick(1.0 / 30.0)
	var t28_poolz_p5: Dictionary = t28_poolz.get_stage_profile()
	var t28_poolz_pos3e: Vector3 = t28_poolz.get_state(t28_poolz_m3).get("position", Vector3.ZERO)
	var t28_poolz_posre: Vector3 = t28_poolz.get_state(t28_poolz_repl).get("position", Vector3.ZERO)
	_check(
		int(t28_poolz_p5.get("slots_scanned", -1)) == 0
			and int(t28_poolz_p5.get("dirty_entities", -1)) == 0
			and int(t28_poolz_p5.get("transforms_written", -1)) == 0
			and int(t28_poolz_p5.get("multi_mesh_uploads", -1)) == 0
			and int(t28_poolz_p5.get("aabb_updates", -1)) == 0
			and int(t28_poolz_p5.get("visibility_writes", -1)) == 0
			and t28_poolz_mm != null
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos1)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_pos3e)
			and _multimesh_contains_origin(t28_poolz_mm, t28_poolz_posre)
			and int(t28_poolz.debug_stats().get("far_visual", -1)) == 3,
		"T28: repeated moving-list removals and slot reuse preserve zero-work clean ticks"
	)
	_t28_mgr = null
	_t28_pool_zero_handle = 0
	t28_poolz.free()

	# Bounded AABB growth: periodic exact-bounds refresh after 600 dirty updates.
	var t28_periodic := BubbleLODManager.new()
	root.add_child(t28_periodic)
	t28_periodic.activate_radius = 0.0
	t28_periodic.deactivate_radius = 0.0
	t28_periodic.spawn_budget_per_frame = 16
	t28_periodic.far_visual_radius = 450.0
	t28_periodic.pool_allow_grow = false
	t28_periodic.register_archetype("t28_periodic", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_periodic_move := int(t28_periodic.spawn("t28_periodic", Vector3(300.0, 0.0, 0.0), 0.0))
	t28_periodic.spawn("t28_periodic", Vector3(0.0, 0.0, 300.0), 0.0)
	t28_periodic.spawn("t28_periodic", Vector3(-300.0, 0.0, 0.0), 0.0)
	t28_periodic.debug_set_focus(Vector3.ZERO)
	t28_periodic.debug_force_tick(1.0 / 30.0)
	t28_periodic.set_entity_velocity(t28_periodic_move, Vector3(0.001, 0.0, 0.0))
	t28_periodic.set_profiling_enabled(true)
	for _i in 600:
		t28_periodic.debug_force_tick(1.0 / 30.0)
	var t28_periodic_600: Dictionary = t28_periodic.get_stage_profile()
	t28_periodic.debug_force_tick(1.0 / 30.0)
	var t28_periodic_601: Dictionary = t28_periodic.get_stage_profile()
	t28_periodic.debug_force_tick(1.0 / 30.0)
	var t28_periodic_602: Dictionary = t28_periodic.get_stage_profile()
	_check(
		int(t28_periodic_600.get("slots_scanned", -1)) == 0
			and int(t28_periodic_600.get("dirty_entities", -1)) == 1
			and int(t28_periodic_601.get("slots_scanned", -1)) > 0
			and int(t28_periodic_601.get("far_entities", -1)) == 3
			and int(t28_periodic_601.get("dirty_entities", -1)) == 3
			and int(t28_periodic_601.get("transforms_written", -1)) == 3
			and int(t28_periodic_601.get("multi_mesh_uploads", -1)) == 1
			and int(t28_periodic_602.get("slots_scanned", -1)) == 0
			and int(t28_periodic_602.get("dirty_entities", -1)) == 1,
		"T28: periodic bounded-bounds policy forces exact full rebuild after 600 dirty updates then resumes incremental"
	)
	t28_periodic.free()

	# Bounded AABB growth: diagonal-growth threshold triggers exact bounds
	# recompute earlier than the periodic limit and shrinks the conservative AABB.
	var t28_growth := BubbleLODManager.new()
	root.add_child(t28_growth)
	t28_growth.activate_radius = 0.0
	t28_growth.deactivate_radius = 0.0
	t28_growth.spawn_budget_per_frame = 16
	t28_growth.far_visual_radius = 450.0
	t28_growth.pool_allow_grow = false
	t28_growth.register_archetype("t28_growth", load("res://Wanderer.tscn") as PackedScene, 0)
	var t28_growth_handle := int(t28_growth.spawn("t28_growth", Vector3(200.0, 0.0, 0.0), 0.0))
	t28_growth.debug_set_focus(Vector3.ZERO)
	t28_growth.debug_force_tick(1.0 / 30.0)
	var t28_growth_far := t28_growth.get_node_or_null("FarVisual_t28_growth") as MultiMeshInstance3D
	t28_growth.set_entity_velocity(t28_growth_handle, Vector3(10.0, 0.0, 0.0))
	t28_growth.set_profiling_enabled(true)
	var t28_growth_trigger := -1
	var t28_growth_before := AABB()
	var t28_growth_after := AABB()
	for i in 200:
		t28_growth_before = t28_growth_far.multimesh.get_custom_aabb()
		t28_growth.debug_force_tick(1.0 / 30.0)
		var gp: Dictionary = t28_growth.get_stage_profile()
		if int(gp.get("slots_scanned", -1)) > 0:
			t28_growth_trigger = i + 1
			t28_growth_after = t28_growth_far.multimesh.get_custom_aabb()
			break
	_check(
		t28_growth_handle != 0 and t28_growth_trigger > 0 and t28_growth_trigger < 600
			and t28_growth_after.size.x < t28_growth_before.size.x - 0.01
			and int(t28_growth.debug_stats().get("far_visual", -1)) == 1,
		"T28: AABB growth threshold triggers earlier exact bounds recompute and shrinks retained bounds"
	)
	t28_growth.free()

	# Cleanup: freeing the manager also frees its pooled child nodes; this
	# proves no dangling node issues on teardown.
	mgr.free()
	var ok := _fail == 0
	print("TESTS ", "PASS" if ok else "FAIL", " (", _fail, " failures)")
	quit(0 if ok else 1)
