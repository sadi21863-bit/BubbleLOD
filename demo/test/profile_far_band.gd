extends SceneTree
## Headless far-band CPU stage profiling harness.
##
## Runs deterministic far-band scenarios matching the rendered benchmark's
## field/seed/proxy geometry (see far_benchmark_scenarios.gd), with only the
## simulation tick path so the opt-in stage profiler separates far-band CPU work
## from rendering. One setup tick captures buffer allocation/reallocation; the
## following ticks measure the scenario steady state. Moving scenarios assign
## horizon-safe velocities to far members so membership stays stable during the
## measured window. `transitions` toggles focus every 15 ticks to exercise the
## full-rebuild fallback while entity counts stay constant.
##
## Run:
##   godot --path demo --headless --script res://test/profile_far_band.gd -- \
##     --counts=10000,25000,50000 --archetypes=single,multi \
##     --scenarios=frozen_far,frozen_far_sparse,frozen_far_moving \
##     --ticks=120
##
## Each case prints one [far-profile-json] line with per-stage timing summaries
## and work counters. Profiling is opt-in in the manager; the normal disabled
## path is untouched and is measured separately as `disabled_steady_tick_ms`.

const FarCases = preload("res://test/far_visual_cases.gd")
const ProxyCases = preload("res://test/far_proxy_cases.gd")
const BenchScenarios = preload("res://test/far_benchmark_scenarios.gd")

const FIELD_HALF_EXTENT := BenchScenarios.FIELD_HALF_EXTENT
const FIELD_SEED := BenchScenarios.FIELD_SEED
const SIM_TICK_HZ := BenchScenarios.SIM_TICK_HZ

const TIMING_KEYS := [
	"total_ms",
	"integration_ms",
	"activation_scan_ms",
	"activation_sort_ms",
	"node_acquire_ms",
	"activation_ms",
	"deactivation_ms",
	"far_collect_ms",
	"far_transform_bounds_ms",
	"far_upload_ms",
	"far_reset_ms",
	"far_archetype_resolve_ms",
	"far_slot_collect_ms",
	"far_layer_prepare_ms",
	"far_transform_ms",
	"far_buffer_populate_ms",
	"far_bounds_ms",
	"far_buffer_grow_ms",
	"far_visible_count_ms",
	"far_buffer_upload_ms",
	"far_aabb_update_ms",
	"far_visibility_ms",
]

const COUNTER_KEYS := [
	"slots_scanned",
	"frozen_slots_scanned",
	"far_entities",
	"dirty_entities",
	"far_layers",
	"far_layers_total",
	"transforms_written",
	"multi_mesh_uploads",
	"aabb_updates",
	"buffer_reallocations",
	"buffer_capacity",
	"buffer_upload_bytes",
	"visibility_writes",
	"visibility_changes",
]


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _summarize_timing(values: Array) -> Dictionary:
	if values.is_empty():
		return {}
	var sorted: Array = values.duplicate()
	sorted.sort()
	var total := 0.0
	for value in sorted:
		total += float(value)
	return {
		"median": float(sorted[sorted.size() / 2]),
		"mean": total / float(sorted.size()),
		"p95": float(sorted[clampi(int(sorted.size() * 0.95), 0, sorted.size() - 1)]),
		"p99": float(sorted[clampi(int(sorted.size() * 0.99), 0, sorted.size() - 1)]),
		"min": float(sorted[0]),
		"max": float(sorted[sorted.size() - 1]),
	}


func _summarize_counter(values: Array) -> Dictionary:
	if values.is_empty():
		return {}
	var sorted: Array = values.duplicate()
	sorted.sort()
	return {
		"median": int(sorted[sorted.size() / 2]),
		"min": int(sorted[0]),
		"max": int(sorted[sorted.size() - 1]),
		"sum": _counter_sum(values),
	}


func _counter_sum(values: Array) -> int:
	var total := 0
	for value in values:
		total += int(value)
	return total


func _apply_focus_for_tick(mgr: BubbleLODManager, scenario: String, tick_index: int) -> void:
	if BenchScenarios.is_transition_scenario(scenario):
		mgr.debug_set_focus(BenchScenarios.focus_for_tick(scenario, tick_index))


func _run_case(scenario: String, archetype_kind: String, count: int, ticks: int) -> Dictionary:
	var scene: PackedScene = FarCases.make_multi_mesh_scene() if archetype_kind == "multi" \
			else load("res://Wanderer.tscn") as PackedScene
	var proxies: Dictionary = ProxyCases.benchmark_proxy_map(archetype_kind)
	var radii := BenchScenarios.radii(scenario)
	# The profiling harness runs `ticks` profiling ticks and `ticks` disabled
	# control ticks; size the motion horizon to cover both plus a safety margin.
	var horizon_seconds := float(ticks * 2) / SIM_TICK_HZ + 1.0

	var mgr := BubbleLODManager.new()
	root.add_child(mgr)
	mgr.activate_radius = float(radii["activate"])
	mgr.deactivate_radius = float(radii["deactivate"])
	mgr.far_visual_radius = float(radii["far"])
	mgr.spawn_budget_per_frame = count
	mgr.pool_allow_grow = true
	mgr.pool_max_size = 0
	mgr.sim_tick_hz = SIM_TICK_HZ
	mgr.set_physics_process(false)
	mgr.register_archetype("b", scene, 0, proxies)

	var rng := RandomNumberGenerator.new()
	rng.seed = FIELD_SEED
	var far_ordinal := 0
	var moving_assigned := 0
	for i in count:
		var x: float = rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
		var z: float = rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
		if x == 0.0 and z == 0.0:
			x = 0.5
		var pos := Vector3(x, 0.0, z)
		var yaw: float = rng.randf() * TAU
		var handle := int(mgr.spawn("b", pos, yaw))
		if handle == 0:
			printerr("[far-profile] spawn failed at ", i)
			mgr.free()
			quit(1)
			return {}
		var dist_sq: float = pos.distance_squared_to(Vector3.ZERO)
		if BenchScenarios.is_far_candidate(scenario, dist_sq):
			if BenchScenarios.should_move_far(scenario, far_ordinal):
				var velocity := BenchScenarios.velocity_for_far_entity(
					scenario, i, pos, horizon_seconds
				)
				if velocity != Vector3.ZERO:
					mgr.set_entity_velocity(handle, velocity)
					moving_assigned += 1
			far_ordinal += 1
	mgr.debug_set_focus(Vector3.ZERO)

	# Capture the first tick (layer creation and buffer growth) separately.
	mgr.set_profiling_enabled(true)
	var tick_index := 0
	_apply_focus_for_tick(mgr, scenario, tick_index)
	mgr.debug_force_tick(1.0 / SIM_TICK_HZ)
	var setup: Dictionary = mgr.get_stage_profile()

	var timing_samples: Dictionary = {}
	for key in TIMING_KEYS:
		timing_samples[key] = []
	var counter_samples: Dictionary = {}
	for key in COUNTER_KEYS:
		counter_samples[key] = []

	for _tick in ticks:
		tick_index += 1
		_apply_focus_for_tick(mgr, scenario, tick_index)
		mgr.debug_force_tick(1.0 / SIM_TICK_HZ)
		var profile: Dictionary = mgr.get_stage_profile()
		for key in TIMING_KEYS:
			var values: Array = timing_samples[key]
			values.append(float(profile.get(key, 0.0)))
		for key in COUNTER_KEYS:
			var values: Array = counter_samples[key]
			values.append(int(profile.get(key, 0)))

	var timing_summary := {}
	for key in TIMING_KEYS:
		timing_summary[key] = _summarize_timing(timing_samples[key])
	var counter_summary := {}
	for key in COUNTER_KEYS:
		counter_summary[key] = _summarize_counter(counter_samples[key])

	# Same workload with profiling disabled: measures the actual normal-path
	# tick cost and the overhead of the enabled profiling path.
	mgr.set_profiling_enabled(false)
	var disabled_tick_samples: Array = []
	for _tick in ticks:
		tick_index += 1
		_apply_focus_for_tick(mgr, scenario, tick_index)
		var start := Time.get_ticks_usec()
		mgr.debug_force_tick(1.0 / SIM_TICK_HZ)
		disabled_tick_samples.append(float(Time.get_ticks_usec() - start) / 1000.0)

	var stats: Dictionary = mgr.debug_stats()
	var version_info: Dictionary = Engine.get_version_info()
	var result := {
		"schema": "bubble_lod.far_band_profile.v2",
		"godot_version": String(version_info.get("string", "unknown")),
		"os": OS.get_name(),
		"cpu": OS.get_processor_name(),
		"logical_cores": OS.get_processor_count(),
		"scenario": scenario,
		"scenario_metadata": BenchScenarios.metadata(scenario),
		"archetype": archetype_kind,
		"geometry": "proxy",
		"entity_count": count,
		"steady_ticks": ticks,
		"motion_horizon_seconds": horizon_seconds,
		"far_candidate_entities": far_ordinal,
		"moving_entities_assigned": moving_assigned,
		"radii": radii,
		"stats_at_end": {
			"active": int(stats.get("active", -1)),
			"frozen": int(stats.get("frozen", -1)),
			"far_visual": int(stats.get("far_visual", -1)),
			"total": int(stats.get("total", -1)),
		},
		"setup_tick": setup,
		"steady_timing": timing_summary,
		"steady_counters": counter_summary,
		"disabled_steady_tick_ms": _summarize_timing(disabled_tick_samples),
	}
	mgr.free()
	return result


func _run() -> void:
	var counts := [10000, 25000, 50000]
	var archetypes := ["single", "multi"]
	var scenarios := ["frozen_far"]
	var ticks := 120
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--counts="):
			counts = []
			for token in arg.trim_prefix("--counts=").split(",", false):
				counts.append(int(token))
		elif arg.begins_with("--archetypes="):
			archetypes = []
			for token in arg.trim_prefix("--archetypes=").split(",", false):
				archetypes.append(token)
		elif arg.begins_with("--scenarios="):
			scenarios = []
			for token in arg.trim_prefix("--scenarios=").split(",", false):
				scenarios.append(token)
		elif arg.begins_with("--ticks="):
			ticks = maxi(1, int(arg.trim_prefix("--ticks=")))
	for scenario in scenarios:
		if not BenchScenarios.SCENARIOS.has(scenario):
			printerr("[far-profile] unknown scenario: ", scenario)
			quit(1)
			return
	for count in counts:
		for kind in archetypes:
			for scenario in scenarios:
				var result := _run_case(scenario, kind, int(count), ticks)
				if result.is_empty():
					return
				print("[far-profile-json] ", JSON.stringify(result))
	print("[far-profile] done counts=", counts, " archetypes=", archetypes,
			" scenarios=", scenarios, " ticks=", ticks)
	quit(0)
