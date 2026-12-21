extends SceneTree
## Focused continuous-focus far-band benchmark.
##
## Keeps the far population constant (entities on a ring well inside
## activate_radius..far_visual_radius) and moves the focus every tick along a
## deterministic small circle. That exercises the continuous-focus case where
## Phase 2B-3 intentionally invalidates the full rebuild on every tick because
## the focus changes every tick.
##
## The measured tick pass runs with stage profiling disabled so tick timings are
## normal production-path timings. A separate counter pass enables profiling and
## collects the per-tick far-band work counters for the same ongoing workload.
## On a baseline without detailed counters (c8aa082) the script derives the
## equivalent counters from the baseline's per-tick far layers/entities and the
## simulator capacity schedule; measured detailed counters are also checked
## against those values on current code.
##
## Run one process per trial, for example:
##   godot --path demo --headless --script res://test/benchmark_continuous_focus.gd -- \
##     --label=current --commit=<sha> --count=50000 --archetype=multi \
##     --warmup=20 --ticks=200 --counter-ticks=120 --trial=1
##
## Emits one `[continuous-focus-json] {...}` line.

const FarCases = preload("res://test/far_visual_cases.gd")

const PREFIX := "[continuous-focus-json] "
const TICK_DELTA := 1.0 / 30.0
const RING_BASE_RADIUS := 300.0
const RING_RADIUS_STEP := 5.0
const RING_RADIUS_VARIANTS := 9
const FOCUS_RADIUS := 20.0
const FOCUS_PHASE_STEP := 0.017


func _initialize() -> void:
	# Run after the first frame so the manager and its nodes are inside the tree.
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _parse_args() -> Dictionary:
	var result := {
		"label": "current",
		"commit": "unknown",
		"build_config": "unknown",
		"profile": "unknown",
		"runtime": "unknown",
		"binary_sha256": "unknown",
		"count": 50000,
		"archetype": "single",
		"warmup": 20,
		"ticks": 200,
		"counter_ticks": 120,
		"trial": 1,
	}
	for arg in OS.get_cmdline_user_args():
		if not arg.begins_with("--"):
			continue
		var body := arg.substr(2)
		var eq := body.find("=")
		if eq < 0:
			continue
		var key := body.substr(0, eq).replace("-", "_")
		var value := body.substr(eq + 1)
		if key in ["count", "warmup", "ticks", "counter_ticks", "trial"]:
			result[key] = int(value)
		elif key in ["label", "commit", "build_config", "profile", "runtime", "binary_sha256", "archetype"]:
			result[key] = value
	return result


func _capacity_for(count: int) -> int:
	# Mirrors SimState::grow(): starts at 256 and doubles per grow.
	var capacity := 256
	while capacity < count:
		capacity *= 2
	return capacity


func _focus_at(step: int) -> Vector3:
	var phase := float(step) * FOCUS_PHASE_STEP
	return Vector3(cos(phase) * FOCUS_RADIUS, 0.0, sin(phase) * FOCUS_RADIUS)


func _build_world(args: Dictionary) -> BubbleLODManager:
	var mgr := BubbleLODManager.new()
	get_root().add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.spawn_budget_per_frame = 0
	mgr.far_visual_radius = 450.0
	mgr.pool_allow_grow = false
	var archetype := String(args["archetype"])
	var scene: PackedScene
	var archetype_name: String
	if archetype == "multi":
		scene = FarCases.make_multi_mesh_scene()
		archetype_name = "continuous_focus_multi"
	else:
		scene = load("res://Wanderer.tscn") as PackedScene
		archetype_name = "continuous_focus_single"
	mgr.register_archetype(archetype_name, scene, 0)
	var count := int(args["count"])
	for i in count:
		var angle := TAU * float(i) / float(maxi(count, 1))
		var radius := RING_BASE_RADIUS + RING_RADIUS_STEP * float(i % RING_RADIUS_VARIANTS)
		var pos := Vector3(cos(angle) * radius, 0.0, sin(angle) * radius)
		mgr.spawn(archetype_name, pos, 0.0)
	return mgr


func _verify_world(mgr: BubbleLODManager, count: int, expected_layers: int) -> Dictionary:
	var stats: Dictionary = mgr.debug_stats()
	var ok := int(stats.get("active", -1)) == 0 \
		and int(stats.get("frozen", -1)) == count \
		and int(stats.get("unsynced", -1)) == 0 \
		and int(stats.get("total", -1)) == count \
		and int(stats.get("far_visual", -1)) == count
	var layers := -1
	var layer_nodes := 0
	for child in mgr.get_children():
		if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
			layer_nodes += 1
			if child.visible:
				layers = maxi(layers, 1)
	return {
		"ok": ok,
		"far_visual": int(stats.get("far_visual", -1)),
		"visible_layer_nodes": layer_nodes,
		"expected_layers": expected_layers,
	}


func _percentile(sorted_values: Array, percentile: float) -> float:
	var n := sorted_values.size()
	if n == 0:
		return 0.0
	var index := int(ceil(percentile / 100.0 * float(n))) - 1
	index = clampi(index, 0, n - 1)
	return float(sorted_values[index])


func _stats_ms(values: Array) -> Dictionary:
	var sorted_values := values.duplicate()
	sorted_values.sort()
	var total := 0.0
	for value in sorted_values:
		total += float(value)
	var n := sorted_values.size()
	var mean := total / float(maxi(n, 1))
	return {
		"mean": snappedf(mean, 0.0001),
		"p50": snappedf(_percentile(sorted_values, 50.0), 0.0001),
		"p95": snappedf(_percentile(sorted_values, 95.0), 0.0001),
		"p99": snappedf(_percentile(sorted_values, 99.0), 0.0001),
		"min": snappedf(float(sorted_values[0]) if n > 0 else 0.0, 0.0001),
		"max": snappedf(float(sorted_values[n - 1]) if n > 0 else 0.0, 0.0001),
		"samples": n,
	}


func _run() -> void:
	var args := _parse_args()
	var count := int(args["count"])
	var archetype := String(args["archetype"])
	var expected_layers := 2 if archetype == "multi" else 1
	var capacity := _capacity_for(count)

	var mgr := _build_world(args)
	var step := 0

	# Warm-up: includes first MultiMesh/layer creation and buffer growth.
	for i in int(args["warmup"]):
		mgr.debug_set_focus(_focus_at(step))
		step += 1
		mgr.debug_force_tick(TICK_DELTA)
	var pre_profile := _verify_world(mgr, count, expected_layers)

	# Measured tick pass: profiling disabled, normal production path.
	mgr.set_profiling_enabled(false)
	var tick_samples_ms: Array = []
	for i in int(args["ticks"]):
		mgr.debug_set_focus(_focus_at(step))
		step += 1
		var start := Time.get_ticks_usec()
		mgr.debug_force_tick(TICK_DELTA)
		var elapsed_us := Time.get_ticks_usec() - start
		tick_samples_ms.append(float(elapsed_us) / 1000.0)
	var post_timing_profile := _verify_world(mgr, count, expected_layers)

	# Counter pass: profiling enabled for a matching continuous-focus window.
	mgr.set_profiling_enabled(true)
	var counter_ticks := int(args["counter_ticks"])
	var full_rebuild_ticks := 0
	var detailed_present := false
	var measured := {
		"slots_scanned": 0,
		"frozen_slots_scanned": 0,
		"dirty_entities": 0,
		"far_entities": 0,
		"far_layers": 0,
		"transforms_written": 0,
		"multi_mesh_uploads": 0,
		"buffer_upload_bytes": 0,
		"aabb_updates": 0,
		"visibility_writes": 0,
		"visibility_changes": 0,
	}
	var derived := {
		"slots_scanned": 0,
		"dirty_entities": 0,
		"far_entities": 0,
		"far_layers": 0,
		"transforms_written": 0,
		"multi_mesh_uploads": 0,
		"buffer_upload_bytes": 0,
		"aabb_updates": 0,
	}
	var validation_errors: Array = []
	var profile_total_ms_sum := 0.0
	var profile_far_collect_ms_sum := 0.0
	var profile_far_transform_bounds_ms_sum := 0.0
	var profile_far_upload_ms_sum := 0.0
	for i in counter_ticks:
		mgr.debug_set_focus(_focus_at(step))
		step += 1
		mgr.debug_force_tick(TICK_DELTA)
		var p: Dictionary = mgr.get_stage_profile()
		detailed_present = p.has("slots_scanned")
		var far_entities := int(p.get("far_entities", -1))
		var far_layers := int(p.get("far_layers", -1))
		var is_full := true
		if detailed_present:
			is_full = int(p.get("slots_scanned", 0)) > 0
		if is_full:
			full_rebuild_ticks += 1
		if far_entities != count or far_layers != expected_layers:
			if validation_errors.size() < 8:
				validation_errors.append("tick %d: far_entities=%d far_layers=%d" % [i, far_entities, far_layers])
		# Derived workload expectations shared by baseline and current code.
		derived["slots_scanned"] += capacity
		derived["dirty_entities"] += far_entities
		derived["far_entities"] += far_entities
		derived["far_layers"] += far_layers
		derived["transforms_written"] += far_entities * far_layers
		derived["multi_mesh_uploads"] += far_layers
		derived["buffer_upload_bytes"] += capacity * 12 * 4 * far_layers
		derived["aabb_updates"] += far_layers
		if detailed_present:
			measured["slots_scanned"] += int(p.get("slots_scanned", -1))
			measured["frozen_slots_scanned"] += int(p.get("frozen_slots_scanned", -1))
			measured["dirty_entities"] += int(p.get("dirty_entities", -1))
			measured["far_entities"] += far_entities
			measured["far_layers"] += far_layers
			measured["transforms_written"] += int(p.get("transforms_written", -1))
			measured["multi_mesh_uploads"] += int(p.get("multi_mesh_uploads", -1))
			measured["buffer_upload_bytes"] += int(p.get("buffer_upload_bytes", -1))
			measured["aabb_updates"] += int(p.get("aabb_updates", -1))
			measured["visibility_writes"] += int(p.get("visibility_writes", -1))
			measured["visibility_changes"] += int(p.get("visibility_changes", -1))
		profile_total_ms_sum += float(p.get("total_ms", 0.0))
		profile_far_collect_ms_sum += float(p.get("far_collect_ms", 0.0))
		profile_far_transform_bounds_ms_sum += float(p.get("far_transform_bounds_ms", 0.0))
		profile_far_upload_ms_sum += float(p.get("far_upload_ms", 0.0))
	mgr.set_profiling_enabled(false)
	var post_counter_profile := _verify_world(mgr, count, expected_layers)

	if detailed_present:
		for key in derived.keys():
			if int(measured[key]) != int(derived[key]):
				if validation_errors.size() < 8:
					validation_errors.append("counter mismatch %s: measured=%d derived=%d" % [key, int(measured[key]), int(derived[key])])
				break

	var counters := measured if detailed_present else derived
	var stats_ms := _stats_ms(tick_samples_ms)
	var args_ok := count > 0 and int(args["ticks"]) > 0 and int(args["counter_ticks"]) > 0
	var validation_ok := args_ok \
		and bool(pre_profile.get("ok", false)) \
		and bool(post_timing_profile.get("ok", false)) \
		and bool(post_counter_profile.get("ok", false)) \
		and validation_errors.is_empty() \
		and full_rebuild_ticks == counter_ticks
	var memory_info: Dictionary = OS.get_memory_info()
	var version_info: Dictionary = Engine.get_version_info()
	var result := {
		"schema": 1,
		"status": "ok" if validation_ok else "invalid",
		"label": String(args["label"]),
		"commit": String(args["commit"]),
		"trial": int(args["trial"]),
		"build": {
			"config": String(args["build_config"]),
			"profile": String(args["profile"]),
			"runtime": String(args["runtime"]),
			"binary_sha256": String(args["binary_sha256"]),
		},
		"config": {
			"count": count,
			"archetype": archetype,
			"capacity": capacity,
			"expected_layers": expected_layers,
			"warmup_ticks": int(args["warmup"]),
			"measured_ticks": int(args["ticks"]),
			"counter_ticks": counter_ticks,
			"tick_delta": TICK_DELTA,
			"focus_path": "circle_radius_%s_step_%s" % [str(FOCUS_RADIUS), str(FOCUS_PHASE_STEP)],
			"ring_radius_range": [RING_BASE_RADIUS, RING_BASE_RADIUS + RING_RADIUS_STEP * float(RING_RADIUS_VARIANTS - 1)],
		},
		"tick_ms": stats_ms,
		"tick_ms_samples": tick_samples_ms,
		"counters": {
			"source": "measured" if detailed_present else "derived_baseline_profile",
			"full_rebuild_ticks": full_rebuild_ticks,
			"clean_ticks": counter_ticks - full_rebuild_ticks,
			"incremental_ticks": 0,
			"detailed_fields_present": detailed_present,
			"measured": measured if detailed_present else null,
			"derived": derived,
			"totals": counters,
			"per_tick": {
				"slots_scanned": float(counters["slots_scanned"]) / float(maxi(counter_ticks, 1)),
				"dirty_entities": float(counters["dirty_entities"]) / float(maxi(counter_ticks, 1)),
				"far_entities": float(counters["far_entities"]) / float(maxi(counter_ticks, 1)),
				"far_layers": float(counters["far_layers"]) / float(maxi(counter_ticks, 1)),
				"transforms_written": float(counters["transforms_written"]) / float(maxi(counter_ticks, 1)),
				"multi_mesh_uploads": float(counters["multi_mesh_uploads"]) / float(maxi(counter_ticks, 1)),
				"buffer_upload_bytes": float(counters["buffer_upload_bytes"]) / float(maxi(counter_ticks, 1)),
				"aabb_updates": float(counters["aabb_updates"]) / float(maxi(counter_ticks, 1)),
				"visibility_writes": (float(measured["visibility_writes"]) / float(maxi(counter_ticks, 1))) if detailed_present else null,
				"visibility_changes": (float(measured["visibility_changes"]) / float(maxi(counter_ticks, 1))) if detailed_present else null,
			},
			"visibility_counter_source": "measured" if detailed_present else "not_instrumented_in_baseline",
			"profiled_tick_total_ms_mean": float(profile_total_ms_sum) / float(maxi(counter_ticks, 1)),
			"profiled_far_collect_ms_mean": float(profile_far_collect_ms_sum) / float(maxi(counter_ticks, 1)),
			"profiled_far_transform_bounds_ms_mean": float(profile_far_transform_bounds_ms_sum) / float(maxi(counter_ticks, 1)),
			"profiled_far_upload_ms_mean": float(profile_far_upload_ms_sum) / float(maxi(counter_ticks, 1)),
		},
		"validation": {
			"ok": validation_ok,
			"pre_profile": pre_profile,
			"post_timing_profile": post_timing_profile,
			"post_counter_profile": post_counter_profile,
			"errors": validation_errors,
		},
		"environment": {
			"godot_version": String(version_info.get("string", "unknown")),
			"godot_build": String(version_info.get("build", "unknown")),
			"os": OS.get_name(),
			"os_version": OS.get_version(),
			"os_distribution": OS.get_distribution_name(),
			"processor": OS.get_processor_name(),
			"logical_cpus": OS.get_processor_count(),
			"memory_info": memory_info,
			"display_driver": DisplayServer.get_name(),
			"utc_datetime": Time.get_datetime_string_from_system(true),
			"machine": OS.get_environment("COMPUTERNAME") if OS.get_environment("COMPUTERNAME") != "" else OS.get_environment("HOSTNAME"),
		},
	}
	mgr.free()
	print(PREFIX, JSON.stringify(result))
	quit(0 if validation_ok else 1)
