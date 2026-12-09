extends SceneTree
## Headless test suite for the bubble_lod extension (BubbleLODManager).
## Run with:
##   godot --path demo --headless --script res://test/run_tests.gd
## Exits 0 on success, 1 on any failure. Covers T1–T19: spawn/activation,
## hysteresis, budget, pooling and the hard cap, watchdog, despawn/reuse,
## save/load/corruption/versioning/fuzzing, time-scale gating, velocity
## integration, focus-loss freeze-all, and the far-visual band.
## The suite waits one process frame so the SceneTree root is inside the tree,
## then drives every transition explicitly via debug_set_focus() +
## debug_force_tick() (T15 awaits real frames to exercise the time policy).
## Spawned entities start with zero velocity unless a test sets one, so asserted
## distances stay exact.

var _fail: int = 0
var _exhausted: bool = false
var _captured_node: Node3D = null
var _focus_lost: bool = false


func _check(cond: bool, name: String) -> void:
	if cond:
		print("[PASS] ", name)
	else:
		_fail += 1
		print("[FAIL] ", name)


func _on_exhausted(_arch: StringName) -> void:
	_exhausted = true


func _on_activated(_index: int, _gen: int, node: Node3D) -> void:
	_captured_node = node


func _on_focus_lost() -> void:
	_focus_lost = true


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

	# Cleanup: freeing the manager also frees its pooled child nodes; this
	# proves no dangling node issues on teardown.
	mgr.free()
	var ok := _fail == 0
	print("TESTS ", "PASS" if ok else "FAIL", " (", _fail, " failures)")
	quit(0 if ok else 1)
