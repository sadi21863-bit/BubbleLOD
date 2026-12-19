extends SceneTree
## Headless far-band CPU stage profiling harness.
##
## Mirrors the rendered benchmark's frozen_far geometry/scene setup (all
## entities within the far band, fixed focus, zero velocity) but runs only the
## simulation tick path so the opt-in stage profiler can separate far-band CPU
## work from rendering. One setup tick captures buffer allocation/reallocation;
## the following steady ticks measure the unchanged/no-op baseline.
##
## Run:
##   godot --path demo --headless --script res://test/profile_far_band.gd -- \
##     --counts=10000,25000,50000 --archetypes=single,multi --ticks=120
##
## Each case prints one [far-profile-json] line with per-stage timing summaries
## and work counters. Profiling is opt-in in the manager; the normal disabled
## path is untouched.

const FarCases = preload("res://test/far_visual_cases.gd")
const ProxyCases = preload("res://test/far_proxy_cases.gd")

const FIELD_HALF_EXTENT := 500.0
const FIELD_SEED := 0xB0BB1E
const FAR_VISUAL_RADIUS := 2000.0
const SIM_TICK_HZ := 30.0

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
	}


func _run_case(archetype_kind: String, count: int, ticks: int) -> Dictionary:
	var scene: PackedScene = FarCases.make_multi_mesh_scene() if archetype_kind == "multi" \
			else load("res://Wanderer.tscn") as PackedScene
	var proxies: Dictionary = ProxyCases.benchmark_proxy_map(archetype_kind)

	var mgr := BubbleLODManager.new()
	root.add_child(mgr)
	mgr.activate_radius = 0.0
	mgr.deactivate_radius = 0.0
	mgr.far_visual_radius = FAR_VISUAL_RADIUS
	mgr.spawn_budget_per_frame = count
	mgr.pool_allow_grow = true
	mgr.pool_max_size = 0
	mgr.sim_tick_hz = SIM_TICK_HZ
	mgr.set_physics_process(false)
	mgr.register_archetype("b", scene, 0, proxies)

	var rng := RandomNumberGenerator.new()
	rng.seed = FIELD_SEED
	for i in count:
		var x: float = rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
		var z: float = rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
		if x == 0.0 and z == 0.0:
			x = 0.5
		var yaw: float = rng.randf() * TAU
		var handle := int(mgr.spawn("b", Vector3(x, 0.0, z), yaw))
		if handle == 0:
			printerr("[far-profile] spawn failed at ", i)
			mgr.free()
			quit(1)
			return {}
	mgr.debug_set_focus(Vector3.ZERO)

	# Capture the first tick (layer creation and buffer growth) separately.
	mgr.set_profiling_enabled(true)
	mgr.debug_force_tick(1.0 / SIM_TICK_HZ)
	var setup: Dictionary = mgr.get_stage_profile()

	var timing_samples: Dictionary = {}
	for key in TIMING_KEYS:
		timing_samples[key] = []
	var counter_samples: Dictionary = {}
	for key in COUNTER_KEYS:
		counter_samples[key] = []

	for tick in ticks:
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

	# Same unchanged workload with profiling disabled: measures the actual
	# normal-path tick cost and the overhead of the enabled profiling path.
	mgr.set_profiling_enabled(false)
	var disabled_tick_samples: Array = []
	for tick in ticks:
		var start := Time.get_ticks_usec()
		mgr.debug_force_tick(1.0 / SIM_TICK_HZ)
		disabled_tick_samples.append(float(Time.get_ticks_usec() - start) / 1000.0)

	var stats: Dictionary = mgr.debug_stats()
	var version_info: Dictionary = Engine.get_version_info()
	var result := {
		"schema": "bubble_lod.far_band_profile.v1",
		"godot_version": String(version_info.get("string", "unknown")),
		"os": OS.get_name(),
		"cpu": OS.get_processor_name(),
		"logical_cores": OS.get_processor_count(),
		"scenario": "frozen_far_static",
		"archetype": archetype_kind,
		"geometry": "proxy",
		"entity_count": count,
		"steady_ticks": ticks,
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
		elif arg.begins_with("--ticks="):
			ticks = maxi(1, int(arg.trim_prefix("--ticks=")))
	for count in counts:
		for kind in archetypes:
			var result := _run_case(kind, int(count), ticks)
			if result.is_empty():
				return
			print("[far-profile-json] ", JSON.stringify(result))
	print("[far-profile] done counts=", counts, " archetypes=", archetypes, " ticks=", ticks)
	quit(0)
