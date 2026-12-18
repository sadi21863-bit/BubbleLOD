extends SceneTree
## Headless scale benchmark for BubbleLODManager.
##
## Run with:
##   godot --path demo --headless --script res://test/benchmark.gd
##   godot --path demo --headless --script res://test/benchmark.gd -- --count=250000
##   godot --path demo --headless --script res://test/benchmark.gd -- --no-far
##   godot --path demo --headless --script res://test/benchmark.gd -- --kinematics-only
##   godot --path demo --headless --script res://test/benchmark.gd -- --archetype=multi
##
## The benchmark spawns entities across a 3000x3000 m field, sweeps the focus
## along a 300 m orbit for 240 forced ticks, and reports spawn cost plus
## tick-time percentiles (p50/p95/p99/max/mean). `--no-far` disables the
## MultiMesh band; `--kinematics-only` leaves the focus unresolved so only
## frozen-slot integration runs; `--archetype=multi` swaps the single-mesh
## Wanderer scene for the nested two-mesh far-visual test archetype. It
## measures the simulation path only; rendering is absent in headless mode.

const FarCases = preload("res://test/far_visual_cases.gd")

const DEFAULT_COUNT := 100000
const TICK_COUNT := 240
const FIELD_HALF_EXTENT := 1500.0
const FOCUS_ORBIT_RADIUS := 300.0


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _run() -> void:
	var count := DEFAULT_COUNT
	var far_enabled := true
	var kinematics_only := false
	var archetype_kind := "single"
	var profile_enabled := false
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--count="):
			count = maxi(1, int(arg.trim_prefix("--count=")))
		elif arg == "--no-far":
			far_enabled = false
		elif arg == "--kinematics-only":
			kinematics_only = true
		elif arg.begins_with("--archetype="):
			archetype_kind = arg.trim_prefix("--archetype=")
		elif arg == "--profile":
			profile_enabled = true
	if archetype_kind != "single" and archetype_kind != "multi":
		printerr("[bench] unknown --archetype=%s (expected single or multi)" % archetype_kind)
		quit(1)
		return
	var scene: PackedScene = load("res://Wanderer.tscn") as PackedScene
	if archetype_kind == "multi":
		scene = FarCases.make_multi_mesh_scene()

	var mgr := BubbleLODManager.new()
	root.add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.far_visual_radius = 450.0 if far_enabled else 0.0
	mgr.spawn_budget_per_frame = 64
	mgr.pool_allow_grow = true
	mgr.pool_max_size = 0
	mgr.register_archetype("w", scene, 512)

	var rng := RandomNumberGenerator.new()
	rng.seed = 0xB0BB1E

	var spawn_start := Time.get_ticks_usec()
	for i in count:
		var handle := int(
			mgr.spawn(
				"w",
				Vector3(
					rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT),
					0.0,
					rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
				),
				rng.randf() * TAU
			)
		)
		if handle == 0:
			printerr("[bench] spawn failed at entity ", i)
			quit(1)
			return
	var spawn_ms := float(Time.get_ticks_usec() - spawn_start) / 1000.0

	# One untimed tick warms the pool and the far-visual MultiMesh capacity.
	if not kinematics_only:
		mgr.debug_set_focus(Vector3.ZERO)
		mgr.debug_force_tick(1.0 / 30.0)

	var stage_keys := [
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
	]
	var stage_samples: Dictionary = {}
	if profile_enabled:
		mgr.set_profiling_enabled(true)
		for key in stage_keys:
			stage_samples[key] = []

	var samples: Array[float] = []
	for i in TICK_COUNT:
		var angle := float(i) / float(TICK_COUNT) * TAU
		var focus := Vector3(cos(angle) * FOCUS_ORBIT_RADIUS, 0.0, sin(angle) * FOCUS_ORBIT_RADIUS)
		var start := Time.get_ticks_usec()
		if not kinematics_only:
			mgr.debug_set_focus(focus)
		mgr.debug_force_tick(1.0 / 30.0)
		samples.append(float(Time.get_ticks_usec() - start) / 1000.0)
		if profile_enabled:
			var stage_profile: Dictionary = mgr.get_stage_profile()
			for key in stage_keys:
				var key_samples: Array = stage_samples[key]
				key_samples.append(float(stage_profile.get(key, 0.0)))

	samples.sort()
	var total := 0.0
	for value in samples:
		total += value
	var stats := mgr.debug_stats()
	var version_info: Dictionary = Engine.get_version_info()

	print(
		"[bench-meta] engine=%s os=%s cpu=%s logical_cores=%d archetype=%s" % [
			String(version_info.get("string", "unknown")),
			OS.get_name(),
			OS.get_processor_name(),
			OS.get_processor_count(),
			archetype_kind,
		]
	)
	print(
		"[bench] entities=%d spawn_ms=%.1f far=%s mode=%s archetype=%s" % [
			count,
			spawn_ms,
			"on" if far_enabled else "off",
			"kinematics" if kinematics_only else "full",
			archetype_kind,
		]
	)
	print(
		"[bench] tick_ms p50=%.3f p95=%.3f p99=%.3f max=%.3f mean=%.3f" % [
			samples[samples.size() / 2],
			samples[int(samples.size() * 0.95)],
			samples[int(samples.size() * 0.99)],
			samples[samples.size() - 1],
			total / float(samples.size()),
		]
	)
	print(
		"[bench] active=%d frozen=%d far_visual=%d total=%d sim_ms=%.3f" % [
			stats["active"],
			stats["frozen"],
			stats["far_visual"],
			stats["total"],
			stats["sim_ms_last_tick"],
		]
	)
	if profile_enabled:
		var median_parts := PackedStringArray()
		var p95_parts := PackedStringArray()
		for key in stage_keys:
			var values: Array = stage_samples[key]
			var sorted_values: Array = values.duplicate()
			sorted_values.sort()
			var median_value: float = float(sorted_values[sorted_values.size() / 2])
			var p95_value: float = float(sorted_values[int(sorted_values.size() * 0.95)])
			median_parts.append("%s=%.4f" % [key, median_value])
			p95_parts.append("%s=%.4f" % [key, p95_value])
		print("[bench-stages-median] " + " ".join(median_parts))
		print("[bench-stages-p95] " + " ".join(p95_parts))
		var last_profile: Dictionary = mgr.get_stage_profile()
		print(
			"[bench-profile] enabled=%s far_layers=%d far_entities=%d" % [
				str(last_profile.get("enabled", false)),
				int(last_profile.get("far_layers", 0)),
				int(last_profile.get("far_entities", 0)),
			]
		)

	mgr.free()
	quit(0)
