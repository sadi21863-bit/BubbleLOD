extends SceneTree
## Headless test suite for the hybrid_sim extension (HybridSimulationManager).
## Run with:
##   godot --path demo --headless --script res://test/run_tests.gd
## Exits 0 on success, 1 on any failure. The suite waits one process frame so
## the SceneTree root is inside the tree, then drives every transition
## explicitly via debug_set_focus() + debug_force_tick(); no further frame
## iteration happens, so asserted distances stay exact (spawned entities have
## zero velocity).

var _fail: int = 0
var _exhausted: bool = false
var _captured_node: Node3D = null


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


func _pool_free(mgr: HybridSimulationManager, arch: StringName = &"w") -> int:
	var stats: Dictionary = mgr.debug_stats()
	var pools: Dictionary = stats.get("pool_free", {})
	return int(pools.get(arch, 0))


func _has_handle(handles: Array, handle: int) -> bool:
	for value in handles:
		if int(value) == handle:
			return true
	return false


func _initialize() -> void:
	# MainLoop._initialize() runs before the SceneTree root enters the tree, so
	# Node3D global transforms are invalid there. Run the suite after the first
	# frame, when the manager and its pooled nodes are inside the tree.
	process_frame.connect(_run_tests, CONNECT_ONE_SHOT)


func _run_tests() -> void:
	var mgr := HybridSimulationManager.new()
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

	# T12: save/load are documented stubs until the M3 milestone.
	_check(
		mgr.save_world("user://hybrid_sim_test.json") == ERR_UNAVAILABLE,
		"T12: save_world stub returns ERR_UNAVAILABLE",
	)
	_check(
		mgr.load_world("user://hybrid_sim_test.json") == ERR_UNAVAILABLE,
		"T12: load_world stub returns ERR_UNAVAILABLE",
	)

	# T13: spawning an unregistered archetype is rejected with a zero handle.
	_check(int(mgr.spawn("does_not_exist", Vector3.ZERO, 0.0)) == 0, "T13: invalid spawn returns 0")

	# Cleanup: freeing the manager also frees its pooled child nodes; this
	# proves no dangling node issues on teardown.
	mgr.free()
	var ok := _fail == 0
	print("TESTS ", "PASS" if ok else "FAIL", " (", _fail, " failures)")
	quit(0 if ok else 1)
