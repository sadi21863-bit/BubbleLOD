extends SceneTree
## Headless measurement of archetype registration cost, including the eager
## far-visual extraction that happens for single-mesh and multi-mesh scenes
## with far visuals configured on or off.
##
## Run with:
##   godot --path demo --headless --script res://test/benchmark_registration.gd
##
## pool=0 isolates registration/probe/far-layer extraction (200 registrations
## per case, warm-up calls excluded). pool=512 is a realistic one-archetype
## registration measured over three fresh managers. `static_delta` is Godot's
## static memory monitor delta for the pool=512 manager; C++ std::vector and
## std::unordered_map allocations made through the system allocator are not
## included in that monitor value.

const FarCases = preload("res://test/far_visual_cases.gd")

const WARMUP_REGISTRATIONS := 5
const POOL0_REGISTRATIONS := 200
const POOL_SIZE := 512
const POOL512_SAMPLES := 3


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _make_manager(far_radius: float) -> BubbleLODManager:
	var mgr := BubbleLODManager.new()
	root.add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.far_visual_radius = far_radius
	mgr.spawn_budget_per_frame = 64
	mgr.pool_allow_grow = true
	mgr.pool_max_size = 0
	return mgr


func _measure_pool0(scene: PackedScene, far_radius: float) -> Dictionary:
	var mgr := _make_manager(far_radius)
	for i in WARMUP_REGISTRATIONS:
		mgr.register_archetype("warm_%d" % i, scene, 0)
	var durations: Array[float] = []
	for i in POOL0_REGISTRATIONS:
		var start := Time.get_ticks_usec()
		mgr.register_archetype("pool0_%d" % i, scene, 0)
		durations.append(float(Time.get_ticks_usec() - start))
	durations.sort()
	var total_us := 0.0
	for value in durations:
		total_us += value
	var mean_us := total_us / float(durations.size())
	var median_us := durations[durations.size() / 2]
	var p95_us := durations[int(durations.size() * 0.95)]
	mgr.free()
	return {
		"mean_us": mean_us,
		"median_us": median_us,
		"p95_us": p95_us,
		"max_us": durations[durations.size() - 1],
	}


func _measure_pool512(scene: PackedScene, far_radius: float) -> Dictionary:
	var durations_ms: Array[float] = []
	var deltas: Array[int] = []
	for sample in POOL512_SAMPLES:
		var mgr := _make_manager(far_radius)
		var before := int(Performance.get_monitor(Performance.MEMORY_STATIC))
		var start := Time.get_ticks_usec()
		mgr.register_archetype("pool512_%d" % sample, scene, POOL_SIZE)
		durations_ms.append(float(Time.get_ticks_usec() - start) / 1000.0)
		var after := int(Performance.get_monitor(Performance.MEMORY_STATIC))
		deltas.append(after - before)
		mgr.free()
	durations_ms.sort()
	deltas.sort()
	return {
		"median_ms": durations_ms[durations_ms.size() / 2],
		"min_ms": durations_ms[0],
		"max_ms": durations_ms[durations_ms.size() - 1],
		"median_static_delta": deltas[deltas.size() / 2],
	}


func _run() -> void:
	var scenes := {
		"single": load("res://Wanderer.tscn") as PackedScene,
		"multi": FarCases.make_multi_mesh_scene(),
	}
	var version_info: Dictionary = Engine.get_version_info()
	print(
		"[reg-meta] engine=%s os=%s cpu=%s logical_cores=%d pool0_registrations=%d pool512_size=%d" % [
			String(version_info.get("string", "unknown")),
			OS.get_name(),
			OS.get_processor_name(),
			OS.get_processor_count(),
			POOL0_REGISTRATIONS,
			POOL_SIZE,
		]
	)
	for kind in ["single", "multi"]:
		for far_enabled in [false, true]:
			var scene: PackedScene = scenes[kind]
			var far_radius := 450.0 if far_enabled else 0.0
			var pool0 := _measure_pool0(scene, far_radius)
			var pool512 := _measure_pool512(scene, far_radius)
			print(
				"[reg] archetype=%s far=%s pool0_mean_us=%.2f pool0_median_us=%.2f pool0_p95_us=%.2f pool0_max_us=%.2f pool512_median_ms=%.3f pool512_min_ms=%.3f pool512_max_ms=%.3f pool512_static_delta_bytes=%d" % [
					kind,
					"on" if far_enabled else "off",
					float(pool0["mean_us"]),
					float(pool0["median_us"]),
					float(pool0["p95_us"]),
					float(pool0["max_us"]),
					float(pool512["median_ms"]),
					float(pool512["min_ms"]),
					float(pool512["max_ms"]),
					int(pool512["median_static_delta"]),
				]
			)
	quit(0)
