extends SceneTree
## Windowed rendered benchmark for BubbleLODManager.
##
## Needs a real rendering context (do NOT pass --headless). Run the built-in
## far-visual/transition verification first, then one measured scenario:
##   godot --path demo --rendering-method forward_plus --resolution 1280x720 \
##     --audio-driver Dummy --script res://test/rendered_benchmark.gd -- --verify-only
##   godot --path demo --rendering-method forward_plus --resolution 1280x720 \
##     --audio-driver Dummy --script res://test/rendered_benchmark.gd -- \
##     --scenario=mixed --archetype=single --count=50000 --warmup=1.5 --duration=4
##
## Population scenarios (same deterministic field, camera and scene geometry):
##   active_only   every entity is an active Node3D; far band off
##   frozen_no_far every entity is frozen and invisible; no SceneNodes/MultiMesh
##   frozen_far    every entity is frozen and rendered through the far band
##   mixed         active within 150 m, far visuals 150-450 m, frozen outside
## Archetypes: single (Wanderer.tscn, 1 far layer), multi (two visible meshes:
## sphere + nested two-surface quad; hidden mesh skipped; 2 far layers).
##
## The measurement window is wall-clock controlled. Scene setup, verification
## and warm-up are timed separately and excluded from frame-time samples.
## Metrics unavailable from the backend are emitted as JSON null, never 0.
## See docs/performance.md and tools/run_rendered_benchmark.py.

const FarCases = preload("res://test/far_visual_cases.gd")
const ProxyCases = preload("res://test/far_proxy_cases.gd")
const BenchScenarios = preload("res://test/far_benchmark_scenarios.gd")

const DEFAULT_COUNT := 10000
const DEFAULT_WARMUP_SECONDS := 1.5
const DEFAULT_DURATION_SECONDS := 3.0
const DEFAULT_MIN_SAMPLES := 5
const DEFAULT_MAX_DURATION_SECONDS := 15.0
const SPOT_CHECK_LIMIT := 8
const FIELD_HALF_EXTENT := 500.0
const FIELD_SEED := 0xB0BB1E
const CAMERA_POSITION := Vector3(0.0, 950.0, 950.0)
const CAMERA_TARGET := Vector3.ZERO
const CAMERA_FOV := 45.0
const SIM_TICK_HZ := 30.0
const MAX_SIM_TICKS_PER_FRAME := 4
const BACKGROUND_COLOR := Color(0.02, 0.03, 0.05, 1.0)
const EXPECTED_RESOLUTION := Vector2i(1280, 720)

const SCENARIOS := [
	"active_only", "frozen_no_far", "frozen_far", "mixed",
	"frozen_far_sparse", "frozen_far_moving", "mixed_sparse", "mixed_moving", "transitions",
]
const ARCHETYPES := ["single", "multi"]

# Parsed arguments.
var _arg_count := DEFAULT_COUNT
var _arg_archetype := "single"
var _arg_scenario := "mixed"
var _arg_far_geometry := "source"
var _arg_warmup := DEFAULT_WARMUP_SECONDS
var _arg_duration := DEFAULT_DURATION_SECONDS
var _arg_min_samples := DEFAULT_MIN_SAMPLES
var _arg_max_duration := DEFAULT_MAX_DURATION_SECONDS
var _arg_verify := true
var _arg_verify_only := false
var _arg_commit := "unknown"
var _arg_trial := 1
var _arg_out_path := ""
var _arg_trace := false

# Scenario / world state.
var _world: Node3D = null
var _manager: BubbleLODManager = null
var _camera: Camera3D = null
var _scene: PackedScene = null
var _expected_active_meshes_per_entity := 1
var _expected_far_layers := 1
var _total_meshes_in_scene := 1
var _far_geometry := "source"
var _far_proxies: Dictionary = {}
var _active_primitives_per_entity := 0
var _far_primitives_per_entity := 0
var _far_layer_primitives: Array = []
var _source_layer_primitives: Array = []
var _expected_far_layer_surfaces: Array = []
var _layer_uses_proxy: Array = []
var _layer_paths: Array = []
var _source_mesh_ids: Array = []
var _proxy_mesh_ids: Array = []
var _proxy_layer_count := 0
var _expected_active := 0
var _expected_far := 0
var _expected_frozen_outside := 0
var _setup_counts: Dictionary = {}
var _measure_counts: Dictionary = {}
var _errors: Array = []
var _warnings: Array = []

# Setup timing / memory snapshots.
var _mem_before: Dictionary = {}
var _mem_at_measure_start: Dictionary = {}
var _spawn_ms := 0.0
var _register_ms := 0.0
var _setup_tick_ms := 0.0
var _setup_total_ms := 0.0
var _world_build_start_usec := 0

# Measurement callbacks / samples.
var _phase := "idle"  # idle -> warmup -> measure -> done
var _phase_start_usec := 0
var _measure_start_usec := 0
var _prev_post_usec := 0
var _current_pre_usec := 0
var _current_process_usec := 0
var _last_driver_process_usec := 0
var _sim_accum_sec := 0.0
var _frame_sim_cpu_ms := 0.0
var _frame_sim_ticks := 0
var _warmup_frames := 0
var _warmup_seconds_actual := 0.0
var _sim_tick_index := 0
var _motion_horizon_seconds := 0.0
var _moving_entities_assigned := 0
var _moving_far_candidate_count := 0
var _finishing := false
var _sampled_sum_frame_ms := 0.0
var _frame_ms: Array = []
var _cpu_logic_ms: Array = []
var _cpu_render_ms: Array = []
var _cpu_frame_ms: Array = []
var _sim_cpu_ms: Array = []
var _sim_ticks: Array = []
var _gpu_ms: Array = []
var _draw_calls: Array = []
var _draw_calls_rs: Array = []
var _rendered_objects: Array = []
var _primitives: Array = []
var _monitor_objects: Array = []
var _monitor_draws: Array = []
var _monitor_prims: Array = []
var _monitor_video_mem: Array = []
var _invariant_errors: Array = []

# Verification state.
var _verify_active_node: Node3D = null
var _verify_scene_instances: Array = []


func _initialize() -> void:
	if not _parse_args():
		quit(1)
		return
	await process_frame
	if DisplayServer.get_name() == "headless":
		printerr("[render-error] rendered_benchmark.gd requires a real rendering context (do not pass --headless)")
		quit(1)
		return
	_configure_rendering()
	await process_frame
	await process_frame
	RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)

	if _arg_verify or _arg_verify_only:
		var verify_ok: bool = await _run_verification()
		if not verify_ok:
			printerr("[render-error] verification failed; not running measurement")
			quit(1)
			return
		if _arg_verify_only:
			print("[verify-json] " + JSON.stringify({
				"ok": true,
				"commit": _arg_commit,
				"environment": _environment_info(),
				"settings": _settings_info(),
			}))
			quit(0)
			return

	if not _build_scenario():
		printerr("[render-error] scenario setup failed: ", "; ".join(_errors))
		quit(1)
		return

	process_frame.connect(_on_process_frame)
	RenderingServer.frame_pre_draw.connect(_on_pre_draw)
	RenderingServer.frame_post_draw.connect(_on_post_draw)
	_phase = "warmup"
	_last_driver_process_usec = 0
	_sim_accum_sec = 0.0
	_phase_start_usec = 0
	_prev_post_usec = 0
	_warmup_frames = 0
	# `_on_post_draw` advances warm-up, measurement and final printing.


func _parse_args() -> bool:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--count="):
			_arg_count = int(arg.trim_prefix("--count="))
		elif arg.begins_with("--archetype="):
			_arg_archetype = arg.trim_prefix("--archetype=")
		elif arg.begins_with("--far-geometry="):
			_arg_far_geometry = arg.trim_prefix("--far-geometry=")
		elif arg.begins_with("--scenario="):
			_arg_scenario = arg.trim_prefix("--scenario=")
		elif arg.begins_with("--warmup="):
			_arg_warmup = float(arg.trim_prefix("--warmup="))
		elif arg.begins_with("--duration="):
			_arg_duration = float(arg.trim_prefix("--duration="))
		elif arg.begins_with("--min-samples="):
			_arg_min_samples = int(arg.trim_prefix("--min-samples="))
		elif arg.begins_with("--max-duration="):
			_arg_max_duration = float(arg.trim_prefix("--max-duration="))
		elif arg.begins_with("--verify="):
			_arg_verify = arg.trim_prefix("--verify=") != "0"
		elif arg == "--verify-only":
			_arg_verify = true
			_arg_verify_only = true
		elif arg == "--no-verify":
			_arg_verify = false
		elif arg.begins_with("--commit="):
			_arg_commit = arg.trim_prefix("--commit=")
		elif arg.begins_with("--trial="):
			_arg_trial = int(arg.trim_prefix("--trial="))
		elif arg.begins_with("--out="):
			_arg_out_path = arg.trim_prefix("--out=")
		elif arg == "--trace":
			_arg_trace = true
		elif arg.begins_with("--"):
			printerr("[render-error] unknown argument: ", arg)
			return false
	if _arg_count < 1:
		printerr("[render-error] --count must be >= 1")
		return false
	if _arg_archetype != "single" and _arg_archetype != "multi":
		printerr("[render-error] --archetype must be single or multi")
		return false
	if not SCENARIOS.has(_arg_scenario):
		printerr("[render-error] --scenario must be one of ", SCENARIOS)
		return false
	if _arg_far_geometry != "source" and _arg_far_geometry != "proxy":
		printerr("[render-error] --far-geometry must be source or proxy")
		return false
	if _arg_warmup < 0.0 or _arg_duration <= 0.0:
		printerr("[render-error] --warmup must be >= 0 and --duration > 0")
		return false
	if _arg_min_samples < 1 or _arg_max_duration < _arg_duration:
		printerr("[render-error] --min-samples must be >= 1 and --max-duration >= --duration")
		return false
	return true


func _configure_rendering() -> void:
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	root.msaa_3d = Viewport.MSAA_DISABLED
	root.msaa_2d = Viewport.MSAA_DISABLED
	root.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	root.use_taa = false
	root.use_debanding = false
	root.scaling_3d_scale = 1.0
	RenderingServer.set_default_clear_color(BACKGROUND_COLOR)


func _scene_for_archetype(kind: String) -> PackedScene:
	if kind == "multi":
		return FarCases.make_multi_mesh_scene()
	return load("res://Wanderer.tscn") as PackedScene


func _all_mesh_instances(node: Node) -> Array:
	var result: Array = []
	_collect_all_meshes(node, result)
	return result


func _collect_all_meshes(node: Node, result: Array) -> void:
	if node is MeshInstance3D:
		result.append(node)
	for child in node.get_children():
		_collect_all_meshes(child, result)


func _mesh_surface_primitive_type(mesh: Mesh, surface: int) -> int:
	if mesh.has_method("surface_get_primitive_type"):
		return int(mesh.call("surface_get_primitive_type", surface))
	if mesh is PrimitiveMesh:
		# Built-in PrimitiveMesh subclasses generate indexed triangle-list
		# surfaces. Their packed array buffers still supply the element count.
		return Mesh.PRIMITIVE_TRIANGLES
	# Custom/imported Mesh implementations without public primitive-type
	# metadata expose triangle lists through get_faces(); use array buffers
	# when available and fall back to triangle-list semantics.
	return Mesh.PRIMITIVE_TRIANGLES


func _mesh_surface_element_count(mesh: Mesh, surface: int) -> int:
	var arrays: Array = mesh.surface_get_arrays(surface)
	if arrays.is_empty():
		return 0
	var indices = arrays[Mesh.ARRAY_INDEX]
	if indices != null and (indices as PackedInt32Array).size() > 0:
		return (indices as PackedInt32Array).size()
	var vertices = arrays[Mesh.ARRAY_VERTEX]
	if vertices != null:
		return (vertices as PackedVector3Array).size()
	return 0


func _primitive_count_from_elements(primitive_type: int, elements: int) -> int:
	match primitive_type:
		Mesh.PRIMITIVE_POINTS:
			return elements
		Mesh.PRIMITIVE_LINES:
			return elements / 2
		Mesh.PRIMITIVE_LINE_STRIP:
			return maxi(0, elements - 1)
		Mesh.PRIMITIVE_TRIANGLES:
			return elements / 3
		Mesh.PRIMITIVE_TRIANGLE_STRIP:
			return maxi(0, elements - 2)
	return 0


func _mesh_primitive_count(mesh: Mesh) -> int:
	if mesh == null:
		return 0
	var total := 0
	for surface in mesh.get_surface_count():
		var primitive_type := _mesh_surface_primitive_type(mesh, surface)
		var elements := _mesh_surface_element_count(mesh, surface)
		total += _primitive_count_from_elements(primitive_type, elements)
	return total


func _mesh_primitive_types(mesh: Mesh) -> Array:
	var types: Array = []
	if mesh == null:
		return types
	for surface in mesh.get_surface_count():
		types.append(_mesh_surface_primitive_type(mesh, surface))
	return types


func _inspect_scene(scene: PackedScene, far_proxies: Dictionary = {}) -> Dictionary:
	var fresh := scene.instantiate()
	var visible: Array = FarCases.visible_mesh_instances(fresh)
	var all_meshes: Array = _all_mesh_instances(fresh)
	var visible_mesh_count: int = visible.size()
	var visible_surface_counts: Array = []
	var active_primitives := 0
	var far_primitives_by_layer: Array = []
	var source_primitives_by_layer: Array = []
	var layer_uses_proxy: Array = []
	var layer_paths: Array = []
	var source_mesh_ids: Array = []
	var proxy_mesh_ids: Array = []
	var expected_layer_surfaces: Array = []
	var expected_layer_primitive_types: Array = []
	var proxy_layers_configured := 0
	for node in visible:
		var mi := node as MeshInstance3D
		var path: NodePath = fresh.get_path_to(mi)
		var source_mesh: Mesh = mi.mesh
		var source_surfaces: int = source_mesh.get_surface_count() if source_mesh != null else 0
		var source_prims := _mesh_primitive_count(source_mesh)
		active_primitives += source_prims
		visible_surface_counts.append(source_surfaces)
		source_primitives_by_layer.append(source_prims)
		layer_paths.append(String(path))
		source_mesh_ids.append(source_mesh.get_instance_id() if source_mesh != null else 0)
		var proxy_mesh: Mesh = far_proxies.get(path, null) as Mesh
		layer_uses_proxy.append(proxy_mesh != null)
		proxy_mesh_ids.append(proxy_mesh.get_instance_id() if proxy_mesh != null else 0)
		if proxy_mesh != null:
			proxy_layers_configured += 1
			far_primitives_by_layer.append(_mesh_primitive_count(proxy_mesh))
			expected_layer_surfaces.append(proxy_mesh.get_surface_count())
			expected_layer_primitive_types.append(_mesh_primitive_types(proxy_mesh))
		else:
			far_primitives_by_layer.append(source_prims)
			expected_layer_surfaces.append(source_surfaces)
			expected_layer_primitive_types.append(_mesh_primitive_types(source_mesh))
	var far_primitives := 0
	for value in far_primitives_by_layer:
		far_primitives += int(value)
	var info := {
		"visible_meshes": visible_mesh_count,
		"all_meshes": all_meshes.size(),
		"visible_surface_counts": visible_surface_counts,
		"visible_triangles": active_primitives,
		"active_primitives": active_primitives,
		"far_primitives": far_primitives,
		"far_layer_primitives": far_primitives_by_layer,
		"source_layer_primitives": source_primitives_by_layer,
		"layer_uses_proxy": layer_uses_proxy,
		"layer_paths": layer_paths,
		"source_mesh_ids": source_mesh_ids,
		"proxy_mesh_ids": proxy_mesh_ids,
		"expected_layer_surfaces": expected_layer_surfaces,
		"expected_layer_primitive_types": expected_layer_primitive_types,
		"proxy_layers_configured": proxy_layers_configured,
	}
	fresh.free()
	return info


func _build_scenario() -> bool:
	_errors.clear()
	_world_build_start_usec = Time.get_ticks_usec()
	_mem_before = _memory_snapshot()
	_scene = _scene_for_archetype(_arg_archetype)
	_far_geometry = _arg_far_geometry
	_far_proxies = ProxyCases.benchmark_proxy_map(_arg_archetype) if _far_geometry == "proxy" else {}
	var scene_info := _inspect_scene(_scene, _far_proxies)
	_expected_active_meshes_per_entity = int(scene_info["visible_meshes"])
	_expected_far_layers = _expected_active_meshes_per_entity
	_total_meshes_in_scene = int(scene_info["all_meshes"])
	_active_primitives_per_entity = int(scene_info["active_primitives"])
	_far_primitives_per_entity = int(scene_info["far_primitives"])
	_far_layer_primitives = (scene_info["far_layer_primitives"] as Array).duplicate()
	_source_layer_primitives = (scene_info["source_layer_primitives"] as Array).duplicate()
	_expected_far_layer_surfaces = (scene_info["expected_layer_surfaces"] as Array).duplicate()
	_layer_uses_proxy = (scene_info["layer_uses_proxy"] as Array).duplicate()
	_layer_paths = (scene_info["layer_paths"] as Array).duplicate()
	_source_mesh_ids = (scene_info["source_mesh_ids"] as Array).duplicate()
	_proxy_mesh_ids = (scene_info["proxy_mesh_ids"] as Array).duplicate()
	_proxy_layer_count = int(scene_info["proxy_layers_configured"])
	if _expected_active_meshes_per_entity < 1 or _active_primitives_per_entity <= 0 or _far_primitives_per_entity <= 0:
		_errors.append("archetype has no visible renderable primitives")
		return false
	if _far_geometry == "proxy" and _proxy_layer_count != _expected_far_layers:
		_errors.append("benchmark proxy map does not cover every visible layer (%d/%d)" % [
			_proxy_layer_count, _expected_far_layers
		])
		return false

	_world = Node3D.new()
	_world.name = "RenderBenchmarkWorld"
	root.add_child(_world)
	_add_controlled_environment(_world)
	_camera = Camera3D.new()
	_camera.name = "BenchmarkCamera"
	_camera.fov = CAMERA_FOV
	_camera.near = 0.5
	_camera.far = 5000.0
	_world.add_child(_camera)
	_camera.global_position = CAMERA_POSITION
	_camera.look_at(CAMERA_TARGET, Vector3.UP)
	_camera.make_current()

	_manager = BubbleLODManager.new()
	_manager.name = "SimManager"
	_world.add_child(_manager)
	_manager.set_physics_process(false)

	_apply_scenario_radii()
	_manager.sim_tick_hz = 30.0
	_manager.spawn_budget_per_frame = _arg_count
	_manager.pool_allow_grow = true
	_manager.pool_max_size = 0

	var register_start := Time.get_ticks_usec()
	_manager.register_archetype("b", _scene, 0, _far_proxies)
	_register_ms = float(Time.get_ticks_usec() - register_start) / 1000.0

	var rng := RandomNumberGenerator.new()
	rng.seed = FIELD_SEED
	var active_target := 0
	var far_target := 0
	var frozen_outside_target := 0
	var far_ordinal := 0
	_moving_entities_assigned = 0
	_motion_horizon_seconds = _arg_warmup + _arg_max_duration + 1.0
	var spawn_start := Time.get_ticks_usec()
	for i in _arg_count:
		var x: float = rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
		var z: float = rng.randf_range(-FIELD_HALF_EXTENT, FIELD_HALF_EXTENT)
		if x == 0.0 and z == 0.0:
			x = 0.5
		var pos := Vector3(x, 0.0, z)
		var yaw: float = rng.randf() * TAU
		var handle := int(_manager.spawn("b", pos, yaw))
		if handle == 0:
			_errors.append("spawn failed at entity %d" % i)
			return false
		var dist_sq: float = pos.distance_squared_to(CAMERA_TARGET)
		match _arg_scenario:
			"active_only":
				if dist_sq <= 2000.0 * 2000.0:
					active_target += 1
			"frozen_no_far":
				frozen_outside_target += 1
			"frozen_far", "frozen_far_sparse", "frozen_far_moving", "transitions":
				if dist_sq > 0.0 and dist_sq <= 2000.0 * 2000.0:
					far_target += 1
			"mixed", "mixed_sparse", "mixed_moving":
				if dist_sq <= 150.0 * 150.0:
					active_target += 1
				elif dist_sq <= 450.0 * 450.0:
					far_target += 1
				else:
					frozen_outside_target += 1
		if BenchScenarios.is_far_candidate(_arg_scenario, dist_sq):
			if BenchScenarios.should_move_far(_arg_scenario, far_ordinal):
				var velocity := BenchScenarios.velocity_for_far_entity(
					_arg_scenario, i, pos, _motion_horizon_seconds
				)
				if velocity != Vector3.ZERO:
					_manager.set_entity_velocity(handle, velocity)
					_moving_entities_assigned += 1
			far_ordinal += 1
	_spawn_ms = float(Time.get_ticks_usec() - spawn_start) / 1000.0
	_moving_far_candidate_count = far_ordinal
	_expected_active = active_target
	_expected_far = far_target
	_expected_frozen_outside = frozen_outside_target

	var initial_stats: Dictionary = _manager.debug_stats()
	if int(initial_stats.get("active", -1)) != 0 \
			or int(initial_stats.get("far_visual", -1)) != 0 \
			or int(initial_stats.get("frozen", -1)) != _arg_count \
			or int(initial_stats.get("total", -1)) != _arg_count:
		_errors.append("initial spawned stats unexpected: %s" % str(initial_stats))

	_manager.debug_set_focus(CAMERA_TARGET)
	_sim_tick_index = 0
	var tick_start := Time.get_ticks_usec()
	_manager.debug_force_tick(1.0 / 30.0)
	_setup_tick_ms = float(Time.get_ticks_usec() - tick_start) / 1000.0

	var stats: Dictionary = _manager.debug_stats()
	var expected_frozen_total := _arg_count - _expected_active
	if int(stats.get("active", -1)) != _expected_active \
			or int(stats.get("frozen", -1)) != expected_frozen_total \
			or int(stats.get("far_visual", -1)) != _expected_far \
			or int(stats.get("unsynced", -1)) != 0 \
			or int(stats.get("total", -1)) != _arg_count:
		_errors.append("post-tick stats mismatch expected active=%d frozen=%d far=%d total=%d, got %s" % [
			_expected_active, expected_frozen_total, _expected_far, _arg_count, str(stats)
		])

	_setup_counts = _collect_structure(stats)
	if not _check_structure(_setup_counts, stats, "setup"):
		pass
	# The benchmark driver advances the manager with fixed debug_force_tick()
	# steps so simulation CPU time is measured separately from GPU waits.
	_manager.set_physics_process(false)
	_setup_total_ms = float(Time.get_ticks_usec() - _world_build_start_usec) / 1000.0
	return _errors.is_empty()


func _apply_scenario_radii() -> void:
	var radii := BenchScenarios.radii(_arg_scenario)
	_manager.activate_radius = float(radii["activate"])
	_manager.deactivate_radius = float(radii["deactivate"])
	_manager.far_visual_radius = float(radii["far"])


func _add_controlled_environment(world: Node3D, background_color: Color = BACKGROUND_COLOR) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = background_color
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.56, 0.64, 0.78)
	env.ambient_light_energy = 0.65
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = false
	env.fog_enabled = false
	env.ssao_enabled = false
	env.ssil_enabled = false
	env.sdfgi_enabled = false
	var world_env := WorldEnvironment.new()
	world_env.name = "BenchmarkEnvironment"
	world_env.environment = env
	world.add_child(world_env)
	var light := DirectionalLight3D.new()
	light.name = "BenchmarkSun"
	light.rotation_degrees = Vector3(-50.0, -30.0, 0.0)
	light.light_energy = 1.0
	light.light_color = Color(1.0, 0.96, 0.9)
	# Shadows are disabled so shadow-map cost is a controlled constant (zero).
	light.shadow_enabled = false
	world.add_child(light)


# ---------------------------------------------------------------------------
# Structure/count validation
# ---------------------------------------------------------------------------

func _collect_structure(stats: Dictionary) -> Dictionary:
	var result := {
		"active_roots": 0,
		"active_visible_mesh_instances": 0,
		"parked_nodes": 0,
		"visible_parked_meshes": 0,
		"far_layers_total": 0,
		"visible_far_layers": 0,
		"visible_multimesh_instances": 0,
		"layer_visible_counts": [],
		"layer_instance_counts": [],
		"layer_surface_counts": [],
		"layer_primitives": [],
		"layer_mesh_ids": [],
		"proxy_layers_verified": 0,
		"proxy_verified": true,
		"hidden_far_layers_with_instances": 0,
		"visible_empty_far_layers": 0,
		"spot_checked_active_roots": 0,
		"spot_checked_active_meshes_visible": 0,
		"spot_checked_active_meshes_total": 0,
		"spot_check_ok": true,
	}
	if _manager == null:
		return result
	var first_roots: Array = []
	var last_roots: Array = []
	var first_limit: int = SPOT_CHECK_LIMIT / 2
	for child in _manager.get_children():
		if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
			_inspect_far_layer(child as MultiMeshInstance3D, result)
		elif String(child.name) == "PoolRoot":
			_inspect_pool_root(child, result)
		elif child is Node3D:
			result["active_roots"] = int(result["active_roots"]) + 1
			if first_roots.size() < first_limit:
				first_roots.append(child)
			last_roots.append(child)
			if last_roots.size() > SPOT_CHECK_LIMIT - first_limit:
				last_roots.pop_front()
	# O(1) validation for normal runs: inspect a bounded spread of active
	# subtrees to confirm visible/hidden mesh counts match the archetype template,
	# then derive the total from the verified template and root count.
	var spot_nodes: Array = []
	var seen := {}
	for bucket in [first_roots, last_roots]:
		for node in bucket:
			var id: int = (node as Object).get_instance_id()
			if not seen.has(id):
				seen[id] = true
				spot_nodes.append(node)
	var spot_ok := true
	for root in spot_nodes:
		var root_node := root as Node3D
		if not root_node.is_visible_in_tree():
			spot_ok = false
		var counts := {"visible_meshes": 0, "all_meshes": 0}
		_count_subtree_meshes(root_node, counts)
		result["spot_checked_active_meshes_visible"] = int(result["spot_checked_active_meshes_visible"]) + int(counts["visible_meshes"])
		result["spot_checked_active_meshes_total"] = int(result["spot_checked_active_meshes_total"]) + int(counts["all_meshes"])
		if int(counts["visible_meshes"]) != _expected_active_meshes_per_entity:
			spot_ok = false
		if int(counts["all_meshes"]) != _total_meshes_in_scene:
			spot_ok = false
	result["spot_checked_active_roots"] = spot_nodes.size()
	result["spot_check_ok"] = spot_ok
	if int(result["active_roots"]) > 0 and not spot_ok:
		_errors.append("active subtree spot check failed (visible hidden-mesh accounting mismatch)")
	result["active_visible_mesh_instances"] = int(result["active_roots"]) * _expected_active_meshes_per_entity
	return result


func _count_subtree_meshes(node: Node, counts: Dictionary) -> void:
	if node is MultiMeshInstance3D:
		return
	if node is MeshInstance3D:
		counts["all_meshes"] = int(counts["all_meshes"]) + 1
		var mi := node as MeshInstance3D
		if mi.mesh != null and mi.is_visible_in_tree():
			counts["visible_meshes"] = int(counts["visible_meshes"]) + 1
	for child in node.get_children():
		_count_subtree_meshes(child, counts)


func _inspect_far_layer(layer: MultiMeshInstance3D, result: Dictionary) -> void:
	result["far_layers_total"] = int(result["far_layers_total"]) + 1
	var mm: MultiMesh = layer.multimesh
	if mm == null or mm.mesh == null:
		_errors.append("far layer %s has null MultiMesh or mesh" % layer.name)
		return
	var surfaces: int = mm.mesh.get_surface_count()
	var visible_count: int = mm.visible_instance_count
	var instance_count: int = mm.instance_count
	var layer_visible: bool = layer.is_visible_in_tree()
	(result["layer_visible_counts"] as Array).append(visible_count)
	(result["layer_instance_counts"] as Array).append(instance_count)
	(result["layer_surface_counts"] as Array).append(surfaces)
	(result["layer_primitives"] as Array).append(_mesh_primitive_count(mm.mesh))
	(result["layer_mesh_ids"] as Array).append(mm.mesh.get_instance_id())
	if visible_count < 0 or visible_count > instance_count:
		_errors.append("far layer %s visible_instance_count %d outside 0..%d" % [
			layer.name, visible_count, instance_count
		])
	if layer_visible:
		if visible_count <= 0:
			result["visible_empty_far_layers"] = int(result["visible_empty_far_layers"]) + 1
		else:
			result["visible_far_layers"] = int(result["visible_far_layers"]) + 1
			result["visible_multimesh_instances"] = int(result["visible_multimesh_instances"]) + visible_count
	elif visible_count > 0:
		result["hidden_far_layers_with_instances"] = int(result["hidden_far_layers_with_instances"]) + 1


func _inspect_pool_root(pool_root: Node, result: Dictionary) -> void:
	var children := pool_root.get_children()
	result["parked_nodes"] = int(result["parked_nodes"]) + children.size()
	for child in children:
		if child is Node3D and (child as Node3D).is_visible_in_tree():
			# A visible parked root is already an error; count its visible meshes.
			result["visible_parked_meshes"] = int(result["visible_parked_meshes"]) + 1
			var counts := {"visible_meshes": 0, "all_meshes": 0}
			_count_subtree_meshes(child, counts)
			result["visible_parked_meshes"] = int(result["visible_parked_meshes"]) + int(counts["visible_meshes"])


func _check_structure(structure: Dictionary, stats: Dictionary, phase_label: String) -> bool:
	var active := int(stats.get("active", -1))
	var frozen := int(stats.get("frozen", -1))
	var far_visual := int(stats.get("far_visual", -1))
	var total := int(stats.get("total", -1))
	if active != _expected_active or far_visual != _expected_far \
			or frozen != _arg_count - _expected_active or total != _arg_count:
		_errors.append("%s stats changed: active=%d frozen=%d far=%d total=%d" % [
			phase_label, active, frozen, far_visual, total
		])
	if int(structure["active_roots"]) != active:
		_errors.append("%s active root count %d != stats.active %d" % [
			phase_label, int(structure["active_roots"]), active
		])
	var expected_active_meshes := active * _expected_active_meshes_per_entity
	if int(structure["active_visible_mesh_instances"]) != expected_active_meshes:
		_errors.append("%s active visible mesh instances %d != expected %d" % [
			phase_label, int(structure["active_visible_mesh_instances"]), expected_active_meshes
		])
	if not bool(structure.get("spot_check_ok", false)):
		_errors.append("%s active-node subtree spot check failed" % phase_label)
	if int(structure["visible_parked_meshes"]) != 0:
		_errors.append("%s parked nodes expose %d visible meshes" % [
			phase_label, int(structure["visible_parked_meshes"])
		])
	var visible_far_layers := int(structure["visible_far_layers"])
	if far_visual > 0:
		if visible_far_layers != _expected_far_layers:
			_errors.append("%s visible far layers %d != expected %d" % [
				phase_label, visible_far_layers, _expected_far_layers
			])
		if int(structure["far_layers_total"]) != _expected_far_layers:
			_errors.append("%s total far layers %d != expected %d" % [
				phase_label, int(structure["far_layers_total"]), _expected_far_layers
			])
		if int(structure["visible_multimesh_instances"]) != far_visual * _expected_far_layers:
			_errors.append("%s visible MultiMesh instances %d != far_visual(%d) * layers(%d)" % [
				phase_label, int(structure["visible_multimesh_instances"]),
				far_visual, _expected_far_layers
			])
		for value in structure["layer_visible_counts"]:
			if int(value) != far_visual:
				_errors.append("%s far layer visible_instance_count %d != far_visual %d" % [
					phase_label, int(value), far_visual
				])
	else:
		if visible_far_layers != 0 or int(structure["visible_multimesh_instances"]) != 0:
			_errors.append("%s far visuals reported while far_visual stats=0" % phase_label)
		if int(structure["far_layers_total"]) != 0:
			_errors.append("%s far layer objects exist while far_visual stats=0" % phase_label)
	if int(structure["hidden_far_layers_with_instances"]) != 0:
		_errors.append("%s hidden far layer retains visible instances" % phase_label)
	if int(structure["visible_empty_far_layers"]) != 0:
		_errors.append("%s visible far layer has zero instances" % phase_label)
	var layer_primitives: Array = structure.get("layer_primitives", [])
	var layer_mesh_ids: Array = structure.get("layer_mesh_ids", [])
	var layer_surface_counts: Array = structure.get("layer_surface_counts", [])
	var proxy_layers_verified := 0
	var proxy_check_ok := true
	if far_visual > 0:
		if layer_primitives.size() != _expected_far_layers \
				or layer_surface_counts.size() != _expected_far_layers \
				or layer_mesh_ids.size() != _expected_far_layers:
			proxy_check_ok = false
			_errors.append("%s far layer metadata counts do not match expected %d layers" % [
				phase_label, _expected_far_layers
			])
		for layer_index in mini(layer_primitives.size(), _expected_far_layers):
			var expected_prims := int(_far_layer_primitives[layer_index])
			if int(layer_primitives[layer_index]) != expected_prims:
				proxy_check_ok = false
				_errors.append("%s far layer %d primitive count %d != expected %d" % [
					phase_label, layer_index, int(layer_primitives[layer_index]), expected_prims
				])
			if int(layer_surface_counts[layer_index]) != int(_expected_far_layer_surfaces[layer_index]):
				proxy_check_ok = false
				_errors.append("%s far layer %d surface count %d != expected %d" % [
					phase_label, layer_index, int(layer_surface_counts[layer_index]),
					int(_expected_far_layer_surfaces[layer_index])
				])
			if bool(_layer_uses_proxy[layer_index]):
				if int(layer_mesh_ids[layer_index]) == int(_source_mesh_ids[layer_index]):
					proxy_check_ok = false
					_errors.append("%s far layer %d still uses its source mesh instead of the configured proxy" % [
						phase_label, layer_index
					])
				else:
					proxy_layers_verified += 1
		if _proxy_layer_count > 0 and proxy_layers_verified != _proxy_layer_count:
			proxy_check_ok = false
			_errors.append("%s proxy layers verified %d != configured %d" % [
				phase_label, proxy_layers_verified, _proxy_layer_count
			])
	structure["proxy_layers_verified"] = proxy_layers_verified
	structure["proxy_verified"] = proxy_check_ok
	var active_visible_meshes := int(structure["active_visible_mesh_instances"])
	var visible_mm_instances := int(structure["visible_multimesh_instances"])
	structure["frozen_outside_far_entities"] = frozen - far_visual
	structure["rendered_instances"] = active_visible_meshes + visible_mm_instances
	structure["visible_scene_objects"] = active_visible_meshes + visible_far_layers
	structure["expected_primitives"] = active * _active_primitives_per_entity + far_visual * _far_primitives_per_entity
	return _errors.is_empty()


func _expected_primitives() -> int:
	return int(_setup_counts.get("expected_primitives", 0))


# ---------------------------------------------------------------------------
# Frame callbacks and measurement
# ---------------------------------------------------------------------------

func _on_process_frame() -> void:
	var now := Time.get_ticks_usec()
	_current_process_usec = now
	if _phase != "warmup" and _phase != "measure":
		_last_driver_process_usec = now
		return
	_frame_sim_cpu_ms = 0.0
	_frame_sim_ticks = 0
	if _manager != null and _last_driver_process_usec > 0:
		var period := 1.0 / SIM_TICK_HZ
		var delta := float(now - _last_driver_process_usec) / 1000000.0
		_sim_accum_sec += minf(delta, period * float(MAX_SIM_TICKS_PER_FRAME))
		var steps := 0
		var start := Time.get_ticks_usec()
		while _sim_accum_sec >= period and steps < MAX_SIM_TICKS_PER_FRAME:
			_sim_accum_sec -= period
			_sim_tick_index += 1
			if BenchScenarios.is_transition_scenario(_arg_scenario):
				_manager.debug_set_focus(BenchScenarios.focus_for_tick(_arg_scenario, _sim_tick_index))
			_manager.debug_force_tick(period)
			steps += 1
		if steps > 0:
			_frame_sim_cpu_ms = float(Time.get_ticks_usec() - start) / 1000.0
			_frame_sim_ticks = steps
	_last_driver_process_usec = now


func _on_pre_draw() -> void:
	if _phase == "measure" or _phase == "warmup":
		_current_pre_usec = Time.get_ticks_usec()


func _on_post_draw() -> void:
	if _finishing or _phase == "done":
		return
	var now := Time.get_ticks_usec()
	if _prev_post_usec == 0:
		# Establish the first presented frame boundary.
		_prev_post_usec = now
		_phase_start_usec = now
		_warmup_frames = 1
		if _arg_warmup <= 0.0:
			_begin_measurement(now)
		return
	if _phase == "warmup":
		_warmup_frames += 1
		_prev_post_usec = now
		if float(now - _phase_start_usec) / 1e6 >= _arg_warmup:
			_warmup_seconds_actual = float(now - _phase_start_usec) / 1e6
			_begin_measurement(now)
		return
	if _phase == "measure":
		_record_sample(now)
		var elapsed := float(now - _measure_start_usec) / 1e6
		var reached_samples := _frame_ms.size() >= _arg_min_samples
		if (elapsed >= _arg_duration and reached_samples) or elapsed >= _arg_max_duration:
			if _frame_ms.size() < _arg_min_samples:
				_warnings.append("sample count %d below min %d at max duration %.1fs" % [
					_frame_ms.size(), _arg_min_samples, _arg_max_duration
				])
			_finishing = true
			_phase = "done"
			process_frame.disconnect(_on_process_frame)
			RenderingServer.frame_pre_draw.disconnect(_on_pre_draw)
			RenderingServer.frame_post_draw.disconnect(_on_post_draw)
			call_deferred("_finalize_measurement", now)


func _begin_measurement(now: int) -> void:
	_phase = "measure"
	_phase_start_usec = now
	_measure_start_usec = now
	_prev_post_usec = now
	_sampled_sum_frame_ms = 0.0
	_frame_ms.clear()
	_cpu_logic_ms.clear()
	_cpu_render_ms.clear()
	_cpu_frame_ms.clear()
	_sim_cpu_ms.clear()
	_sim_ticks.clear()
	_gpu_ms.clear()
	_draw_calls.clear()
	_draw_calls_rs.clear()
	_rendered_objects.clear()
	_primitives.clear()
	_monitor_objects.clear()
	_monitor_draws.clear()
	_monitor_prims.clear()
	_monitor_video_mem.clear()
	_invariant_errors.clear()
	_errors.clear()
	var stats: Dictionary = _manager.debug_stats()
	_measure_counts = _collect_structure(stats)
	_check_structure(_measure_counts, stats, "measurement start")
	_mem_at_measure_start = _memory_snapshot()


func _record_sample(now: int) -> void:
	var frame_ms: float = float(now - _prev_post_usec) / 1000.0
	var cpu_logic_ms: float = float(maxi(_current_pre_usec - _current_process_usec, 0)) / 1000.0
	var vp := root.get_viewport_rid()
	var cpu_render_ms: float = float(RenderingServer.viewport_get_measured_render_time_cpu(vp))
	var gpu_ms: float = float(RenderingServer.viewport_get_measured_render_time_gpu(vp))
	var cpu_frame_ms: float = cpu_logic_ms + cpu_render_ms
	var perf_draw := int(round(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)))
	var rs_draw := int(RenderingServer.get_rendering_info(
		RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME))
	var perf_objects := int(round(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)))
	var rs_objects := int(RenderingServer.get_rendering_info(
		RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME))
	var perf_primitives := int(round(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)))
	var rs_primitives := int(RenderingServer.get_rendering_info(
		RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME))
	var expected_primitives := _expected_primitives()
	if perf_primitives != expected_primitives or rs_primitives != expected_primitives:
		if _invariant_errors.is_empty():
			_invariant_errors.append(
				"primitive count mismatch at sample %d: perf=%d rs=%d expected=%d" % [
					_frame_ms.size(), perf_primitives, rs_primitives, expected_primitives
				]
			)
	if perf_draw != rs_draw:
		if _invariant_errors.is_empty():
			_invariant_errors.append("draw call monitors disagree: perf=%d rs=%d" % [perf_draw, rs_draw])
	if perf_objects != rs_objects:
		if _invariant_errors.is_empty():
			_invariant_errors.append("object monitors disagree: perf=%d rs=%d" % [
				perf_objects, rs_objects
			])
	_frame_ms.append(frame_ms)
	_cpu_logic_ms.append(cpu_logic_ms)
	_cpu_render_ms.append(cpu_render_ms)
	_cpu_frame_ms.append(cpu_frame_ms)
	_sim_cpu_ms.append(_frame_sim_cpu_ms)
	_sim_ticks.append(_frame_sim_ticks)
	_gpu_ms.append(gpu_ms)
	_draw_calls.append(perf_draw)
	_draw_calls_rs.append(rs_draw)
	_rendered_objects.append(perf_objects)
	_primitives.append(perf_primitives)
	_monitor_video_mem.append(int(round(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED))))
	_sampled_sum_frame_ms += frame_ms
	if _arg_trace and _frame_ms.size() <= 8:
		print("[trace] n=%d interval=%.3f gap_post_proc=%.3f proc_pre=%.3f pre_post=%.3f sim_ticks=%d sim_ms=%.3f process_ms=%.3f cpu_render=%.3f gpu=%.3f" % [
			_frame_ms.size(), frame_ms,
			float(maxi(_current_process_usec - _prev_post_usec, 0)) / 1000.0,
			float(maxi(_current_pre_usec - _current_process_usec, 0)) / 1000.0,
			float(maxi(now - _current_pre_usec, 0)) / 1000.0,
			_frame_sim_ticks, _frame_sim_cpu_ms, cpu_logic_ms, cpu_render_ms, gpu_ms
		])
	_prev_post_usec = now


func _stats_for(values: Array) -> Dictionary:
	if values.is_empty():
		return {
			"count": 0, "mean": null, "min": null, "p50": null, "p95": null, "p99": null, "max": null
		}
	var sorted: Array = values.duplicate()
	sorted.sort()
	var n: int = sorted.size()
	var total := 0.0
	for v in values:
		total += float(v)
	return {
		"count": n,
		"mean": total / float(n),
		"min": float(sorted[0]),
		"p50": float(sorted[clampi(int(floor(n * 0.50)), 0, n - 1)]),
		"p95": float(sorted[clampi(int(floor(n * 0.95)), 0, n - 1)]),
		"p99": float(sorted[clampi(int(floor(n * 0.99)), 0, n - 1)]),
		"max": float(sorted[n - 1]),
	}


func _one_percent_low_fps(values_ms: Array) -> Dictionary:
	if values_ms.is_empty():
		return {"fps": null, "samples": 0, "threshold_ms": null}
	var sorted: Array = values_ms.duplicate()
	sorted.sort()
	var n: int = sorted.size()
	var k: int = maxi(1, int(floor(float(n) * 0.01)))
	var total := 0.0
	for i in k:
		total += float(sorted[n - 1 - i])
	var avg_worst_ms := total / float(k)
	return {
		"fps": 1000.0 / avg_worst_ms,
		"slowest_frames": k,
		"worst_avg_ms": avg_worst_ms,
	}


func _finalize_measurement(now: int) -> void:
	var stats: Dictionary = _manager.debug_stats()
	var end_structure := _collect_structure(stats)
	_check_structure(end_structure, stats, "measurement end")
	var sampled_seconds: float = _sampled_sum_frame_ms / 1000.0
	var frame_stats := _stats_for(_frame_ms)
	var cpu_stats := _stats_for(_cpu_frame_ms)
	var cpu_logic_stats := _stats_for(_cpu_logic_ms)
	var cpu_render_stats := _stats_for(_cpu_render_ms)
	var sim_cpu_stats := _stats_for(_sim_cpu_ms)
	var sim_ticks_stats := _stats_for(_sim_ticks)
	var gpu_stats := _stats_for(_gpu_ms)
	var draw_stats := _stats_for(_draw_calls)
	var prim_stats := _stats_for(_primitives)
	var object_stats := _stats_for(_rendered_objects)
	var video_mem_stats := _stats_for(_monitor_video_mem)
	var expected_primitives := _expected_primitives()
	var mean_frame_ms: float = float(frame_stats["mean"]) if frame_stats["mean"] != null else 0.0
	var low_1 := _one_percent_low_fps(_frame_ms)
	var average_fps = 1000.0 / mean_frame_ms if mean_frame_ms > 0.0 else null

	var driver := RenderingServer.get_current_rendering_driver_name()
	var gpu_supported := driver.begins_with("vulkan")
	var gpu_available := gpu_supported
	var gpu_result: Dictionary
	if gpu_available:
		gpu_result = {
			"available": true,
			"source": "RenderingServer.viewport_get_measured_render_time_gpu",
			"ms": gpu_stats,
			"all_samples_zero": _all_values_equal(_gpu_ms, 0.0),
		}
	else:
		gpu_result = {
			"available": false,
			"reason": "backend '%s' does not expose viewport GPU render timing (reported 0.0)" % driver,
			"source": "RenderingServer.viewport_get_measured_render_time_gpu",
			"ms": {"count": _gpu_ms.size(), "mean": null, "min": null, "p50": null,
				"p95": null, "p99": null, "max": null},
		}

	var end_counts := {
		"active_entities": int(stats.get("active", -1)),
		"frozen_entities": int(stats.get("frozen", -1)),
		"frozen_outside_far_entities": int(end_structure.get("frozen_outside_far_entities", -1)),
		"far_visual_entities": int(stats.get("far_visual", -1)),
		"unsynced_entities": int(stats.get("unsynced", -1)),
		"total_entities": int(stats.get("total", -1)),
		"active_roots_in_tree": int(_measure_counts.get("active_roots", -1)),
		"active_visible_mesh_instances": int(_measure_counts.get("active_visible_mesh_instances", -1)),
		"multimesh_layers_total": int(_measure_counts.get("far_layers_total", -1)),
		"visible_multimesh_layers": int(_measure_counts.get("visible_far_layers", -1)),
		"visible_multimesh_instances": int(_measure_counts.get("visible_multimesh_instances", -1)),
		"rendered_instances": int(_measure_counts.get("rendered_instances", -1)),
		"visible_scene_objects": int(_measure_counts.get("visible_scene_objects", -1)),
		"layer_visible_counts": _measure_counts.get("layer_visible_counts", []),
		"layer_instance_counts": _measure_counts.get("layer_instance_counts", []),
		"layer_surface_counts": _measure_counts.get("layer_surface_counts", []),
		"parked_nodes": int(_measure_counts.get("parked_nodes", -1)),
		"visible_parked_meshes": int(_measure_counts.get("visible_parked_meshes", -1)),
		"hidden_far_layers_with_instances": int(_measure_counts.get("hidden_far_layers_with_instances", -1)),
		"visible_empty_far_layers": int(_measure_counts.get("visible_empty_far_layers", -1)),
		"spot_checked_active_roots": int(_measure_counts.get("spot_checked_active_roots", -1)),
		"spot_checked_active_meshes_visible": int(_measure_counts.get("spot_checked_active_meshes_visible", -1)),
		"spot_checked_active_meshes_total": int(_measure_counts.get("spot_checked_active_meshes_total", -1)),
		"spot_check_ok": bool(_measure_counts.get("spot_check_ok", false)),
		"primitives": int(prim_stats["p50"]) if prim_stats["p50"] != null else -1,
		"primitives_expected": expected_primitives,
		"far_geometry": _far_geometry,
		"active_primitives_per_entity": _active_primitives_per_entity,
		"far_primitives_per_entity": _far_primitives_per_entity,
		"far_layer_primitives_expected": _far_layer_primitives.duplicate(),
		"far_layer_primitives_actual": _measure_counts.get("layer_primitives", []),
		"far_proxy_layers_configured": _proxy_layer_count,
		"far_proxy_layers_verified": int(_measure_counts.get("proxy_layers_verified", 0)),
		"far_proxy_verification_passed": bool(_measure_counts.get("proxy_verified", false)),
		"primitives_range": [int(prim_stats["min"]) if prim_stats["min"] != null else -1,
			int(prim_stats["max"]) if prim_stats["max"] != null else -1],
		"draw_calls": int(draw_stats["p50"]) if draw_stats["p50"] != null else -1,
		"draw_calls_range": [int(draw_stats["min"]) if draw_stats["min"] != null else -1,
			int(draw_stats["max"]) if draw_stats["max"] != null else -1],
		"draw_calls_renderserver": int(_draw_calls_rs[0]) if not _draw_calls_rs.is_empty() else -1,
		"renderer_objects_monitor": int(object_stats["p50"]) if object_stats["p50"] != null else -1,
		"renderer_objects_monitor_range": [int(object_stats["min"]) if object_stats["min"] != null else -1,
			int(object_stats["max"]) if object_stats["max"] != null else -1],
		"renderer_objects_monitor_note": "Raw Godot RENDER_TOTAL_OBJECTS_IN_FRAME. It counted hidden MeshInstance3D children of the multi archetype (3 per active entity vs 2 visible). Use active_visible_mesh_instances + visible_multimesh_layers for validated scene objects.",
		"end_counts_match": (
			int(stats.get("active", -1)) == _expected_active
			and int(stats.get("far_visual", -1)) == _expected_far
			and int(stats.get("total", -1)) == _arg_count
		),
	}
	if not bool(end_counts["end_counts_match"]):
		_errors.append("counts drifted during measurement: %s" % str(stats))
	_errors.append_array(_invariant_errors)

	var mem_end := _memory_snapshot()
	var memory_info := {
		"baseline_before_world": _mem_before,
		"at_measurement_start": _mem_at_measure_start,
		"at_measurement_end": mem_end,
		"static_delta_bytes": int(mem_end.get("static_bytes", 0)) - int(_mem_before.get("static_bytes", 0)),
		"video_delta_bytes": int(mem_end.get("video_memory_bytes", 0)) - int(_mem_before.get("video_memory_bytes", 0)),
		"frame_video_memory_bytes": video_mem_stats,
	}
	var workload := _workload_info()
	workload["warmup_frames"] = _warmup_frames
	workload["warmup_seconds_actual"] = _warmup_seconds_actual
	workload["measurement_requested_seconds"] = _arg_duration
	workload["measurement_min_samples_requested"] = _arg_min_samples
	workload["measurement_max_duration_seconds"] = _arg_max_duration
	workload["measurement_elapsed_seconds"] = float(now - _measure_start_usec) / 1e6
	workload["sampled_seconds"] = sampled_seconds
	workload["samples"] = _frame_ms.size()
	workload["register_ms"] = _register_ms
	workload["spawn_ms"] = _spawn_ms
	workload["setup_tick_ms"] = _setup_tick_ms
	workload["setup_total_ms"] = _setup_total_ms
	workload["warmup_seconds_requested"] = _arg_warmup
	workload["scenario_expected_active"] = _expected_active
	workload["scenario_expected_far"] = _expected_far
	workload["scenario_expected_frozen_outside"] = _expected_frozen_outside

	var result := {
		"schema": "bubble_lod.rendered_benchmark.v1",
		"ok": _errors.is_empty(),
		"errors": _errors.duplicate(),
		"warnings": _warnings.duplicate(),
		"commit": _arg_commit,
		"trial": _arg_trial,
		"completed_utc": Time.get_datetime_string_from_system(true),
		"environment": _environment_info(),
		"settings": _settings_info(),
		"workload": workload,
		"counts": end_counts,
		"frame_time": {
			"ms": frame_stats,
			"average_fps": average_fps,
			"one_percent_low_fps": low_1["fps"],
			"one_percent_low_slowest_frames": low_1["slowest_frames"],
			"one_percent_low_worst_avg_ms": low_1["worst_avg_ms"],
		},
		"cpu_frame_time": {
			"definition": "CPU frame time = (scene process_frame -> frame_pre_draw, including benchmark-driven simulation ticks and scene processing) + RenderingServer viewport measured CPU render time; excludes GPU/present wait and OS/engine loop overhead.",
			"ms": cpu_stats,
			"process_to_pre_draw_ms": cpu_logic_stats,
			"render_ms": cpu_render_stats,
			"simulation_cpu_ms": sim_cpu_stats,
			"simulation_ticks_per_frame": sim_ticks_stats,
		},
		"gpu_frame_time": gpu_result,
		"memory": memory_info,
		"verification": {
			"pixel_and_transition_checks_run_in_process": _arg_verify or _arg_verify_only,
			"per_frame_structure_invariants": _errors.is_empty(),
		},
	}
	if _errors.is_empty():
		_print_success(result)
	else:
		_print_failure(result)
	if not _arg_out_path.is_empty():
		var out_file := FileAccess.open(_arg_out_path, FileAccess.WRITE)
		if out_file == null:
			printerr("[render-error] could not write --out=", _arg_out_path)
		else:
			out_file.store_string(JSON.stringify(result, "  "))
			out_file.close()
	quit(0 if _errors.is_empty() else 1)


func _all_values_equal(values: Array, target: float) -> bool:
	if values.is_empty():
		return true
	for v in values:
		if absf(float(v) - target) > 0.0000001:
			return false
	return true


func _memory_snapshot() -> Dictionary:
	return {
		"static_bytes": int(round(Performance.get_monitor(Performance.MEMORY_STATIC))),
		"static_peak_bytes": int(round(Performance.get_monitor(Performance.MEMORY_STATIC_MAX))),
		"video_memory_bytes": int(round(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED))),
		"buffer_memory_bytes": int(round(Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED))),
		"object_count": int(round(Performance.get_monitor(Performance.OBJECT_COUNT))),
		"node_count": int(round(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))),
		"orphan_node_count": int(round(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))),
	}


func _environment_info() -> Dictionary:
	var version_info: Dictionary = Engine.get_version_info()
	var screen_size := DisplayServer.screen_get_size()
	var window_size := DisplayServer.window_get_size()
	var root_size := root.size
	return {
		"godot_version": String(version_info.get("string", "unknown")),
		"godot_version_info": version_info,
		"os": OS.get_name(),
		"os_version": OS.get_version(),
		"cpu": OS.get_processor_name(),
		"logical_cores": OS.get_processor_count(),
		"memory_info": OS.get_memory_info(),
		"display_server": DisplayServer.get_name(),
		"screen_size": [screen_size.x, screen_size.y],
		"window_size": [window_size.x, window_size.y],
		"viewport_size": [root_size.x, root_size.y],
		"window_mode": DisplayServer.window_get_mode(),
		"renderer": {
			"driver": RenderingServer.get_current_rendering_driver_name(),
			"method": RenderingServer.get_current_rendering_method(),
			"adapter": RenderingServer.get_video_adapter_name(),
			"vendor": RenderingServer.get_video_adapter_vendor(),
			"adapter_type": RenderingServer.get_video_adapter_type(),
			"api_version": RenderingServer.get_video_adapter_api_version(),
		},
		"cmdline_args": OS.get_cmdline_args(),
		"user_args": OS.get_cmdline_user_args(),
	}


func _settings_info() -> Dictionary:
	var shadow_size = ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/size", -1)
	var shadow_mode = ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/soft_shadow_filter_quality", -1)
	return {
		"resolution_expected": [EXPECTED_RESOLUTION.x, EXPECTED_RESOLUTION.y],
		"resolution_actual": [root.size.x, root.size.y],
		"vsync_mode": DisplayServer.window_get_vsync_mode(),
		"vsync_disabled": DisplayServer.window_get_vsync_mode() == DisplayServer.VSYNC_DISABLED,
		"max_fps": Engine.max_fps,
		"msaa_3d": int(root.msaa_3d),
		"msaa_2d": int(root.msaa_2d),
		"screen_space_aa": int(root.screen_space_aa),
		"use_taa": root.use_taa,
		"use_debanding": root.use_debanding,
		"scaling_3d_scale": root.scaling_3d_scale,
		"scaling_3d_mode": root.scaling_3d_mode,
		"physics_ticks_per_second": Engine.physics_ticks_per_second,
		"max_physics_steps_per_frame": Engine.max_physics_steps_per_frame,
		"viewport_measure_render_time": true,
		"shadow_enabled": false,
		"shadow_note": "Benchmark sun has shadow_enabled=false; no other shadow-casting lights.",
		"directional_shadow_size_setting": shadow_size,
		"soft_shadow_filter_quality_setting": shadow_mode,
		"environment": {
			"background": "solid %s" % BACKGROUND_COLOR,
			"ambient_energy": 0.65,
			"glow": false, "fog": false, "ssao": false, "ssil": false, "sdfgi": false,
		},
	}


func _workload_info() -> Dictionary:
	return {
		"scenario": _arg_scenario,
		"archetype": _arg_archetype,
		"far_geometry": _far_geometry,
		"far_proxy_layers_configured": _proxy_layer_count,
		"far_layer_paths": _layer_paths,
		"far_layer_uses_proxy": _layer_uses_proxy,
		"primitive_counting": "Mesh surface primitive types and array/index element counts",
		"entity_count": _arg_count,
		"field_half_extent": FIELD_HALF_EXTENT,
		"seed": FIELD_SEED,
		"focus": [CAMERA_TARGET.x, CAMERA_TARGET.y, CAMERA_TARGET.z],
		"camera_position": [CAMERA_POSITION.x, CAMERA_POSITION.y, CAMERA_POSITION.z],
		"camera_target": [CAMERA_TARGET.x, CAMERA_TARGET.y, CAMERA_TARGET.z],
		"camera_fov": CAMERA_FOV,
		"activate_radius": _manager.activate_radius if _manager != null else -1.0,
		"deactivate_radius": _manager.deactivate_radius if _manager != null else -1.0,
		"far_visual_radius": _manager.far_visual_radius if _manager != null else -1.0,
		"sim_tick_hz": _manager.sim_tick_hz if _manager != null else -1.0,
		"motion_mode": BenchScenarios.motion_mode(_arg_scenario),
		"moving_entities_assigned": _moving_entities_assigned,
		"moving_far_candidate_count": _moving_far_candidate_count,
		"motion_horizon_seconds": _motion_horizon_seconds,
		"scenario_metadata": BenchScenarios.metadata(_arg_scenario),
		"simulation_ticks_executed": _sim_tick_index,
		"spawn_budget_per_frame": _manager.spawn_budget_per_frame if _manager != null else -1,
		"pool_size_registered": 0,
		"pool_allow_grow": true,
		"pool_max_size": 0,
		"archetype_total_mesh_instances": _total_meshes_in_scene,
		"archetype_visible_mesh_instances_per_entity": _expected_active_meshes_per_entity,
		"active_primitives_per_entity": _active_primitives_per_entity,
		"far_primitives_per_entity": _far_primitives_per_entity,
		"source_layer_primitives": _source_layer_primitives,
		"far_layer_primitives_expected": _far_layer_primitives,
		"expected_far_layer_surface_counts": _expected_far_layer_surfaces,
		"expected_far_layers": _expected_far_layers,
		"measurement_clock": "wall_clock_frame_post_draw",
		"simulation_driver": "benchmark fixed-step accumulator calls debug_force_tick() at 30 Hz in process_frame, max 4 ticks/frame; manager _physics_process disabled",
		"simulation_tick_hz": SIM_TICK_HZ,
		"max_simulation_ticks_per_frame": MAX_SIM_TICKS_PER_FRAME,
	}


func _print_success(result: Dictionary) -> void:
	var workload: Dictionary = result["workload"]
	var counts: Dictionary = result["counts"]
	var ft: Dictionary = result["frame_time"]
	var fms: Dictionary = ft["ms"]
	var cpu: Dictionary = result["cpu_frame_time"]["ms"]
	var gpu: Dictionary = result["gpu_frame_time"]
	var mem: Dictionary = result["memory"]
	var renderer: Dictionary = result["environment"]["renderer"]
	print("[render-run] commit=%s trial=%d scenario=%s archetype=%s far_geometry=%s count=%d" % [
		result["commit"], int(result["trial"]), workload["scenario"],
		workload["archetype"], workload["far_geometry"], int(workload["entity_count"])
	])
	print("[render-config] godot=%s driver=%s method=%s adapter=%s api=%s" % [
		result["environment"]["godot_version"], renderer["driver"], renderer["method"],
		renderer["adapter"], renderer["api_version"]
	])
	print("[render-config] resolution=%dx%d vsync=%d max_fps=%d msaa=%d aa=%d taa=%s shadows=off fov=%.1f" % [
		int(root.size.x), int(root.size.y), int(result["settings"]["vsync_mode"]),
		int(result["settings"]["max_fps"]), int(result["settings"]["msaa_3d"]),
		int(result["settings"]["screen_space_aa"]), str(result["settings"]["use_taa"]),
		float(workload["camera_fov"])
	])
	print("[render-config] warmup_s=%.3f measure_s_requested=%.3f min_samples=%d max_duration_s=%.1f elapsed_s=%.3f samples=%d register_ms=%.2f spawn_ms=%.2f setup_tick_ms=%.2f setup_total_ms=%.2f" % [
		float(workload["warmup_seconds_actual"]), float(workload["measurement_requested_seconds"]),
		int(workload["measurement_min_samples_requested"]), float(workload["measurement_max_duration_seconds"]),
		float(workload["measurement_elapsed_seconds"]), int(workload["samples"]),
		float(workload["register_ms"]), float(workload["spawn_ms"]),
		float(workload["setup_tick_ms"]), float(workload["setup_total_ms"])
	])
	print("[render-counts] active=%d frozen=%d frozen_outside_far=%d far_visual=%d total=%d active_meshes=%d far_layers_total=%d visible_far_layers=%d visible_multimesh_instances=%d rendered_instances=%d visible_scene_objects=%d renderer_objects_monitor=%d draw_calls=%d primitives=%d expected_primitives=%d" % [
		int(counts["active_entities"]), int(counts["frozen_entities"]),
		int(counts["frozen_outside_far_entities"]), int(counts["far_visual_entities"]),
		int(counts["total_entities"]), int(counts["active_visible_mesh_instances"]),
		int(counts["multimesh_layers_total"]), int(counts["visible_multimesh_layers"]),
		int(counts["visible_multimesh_instances"]), int(counts["rendered_instances"]),
		int(counts["visible_scene_objects"]), int(counts["renderer_objects_monitor"]),
		int(counts["draw_calls"]), int(counts["primitives"]), int(counts["primitives_expected"])
	])
	print("[render-proxy] geometry=%s configured_layers=%d verified_layers=%d active_primitives_per_entity=%d far_primitives_per_entity=%d layer_primitives=%s proxy_verified=%s" % [
		String(counts["far_geometry"]), int(counts["far_proxy_layers_configured"]),
		int(counts["far_proxy_layers_verified"]), int(counts["active_primitives_per_entity"]),
		int(counts["far_primitives_per_entity"]), str(_far_layer_primitives),
		str(bool(counts["far_proxy_verification_passed"]))
	])
	print("[render-motion] scenario=%s mode=%s moving_assigned=%d far_candidates=%d horizon_s=%.2f ticks_executed=%d" % [
		String(workload["scenario"]), String(workload["motion_mode"]),
		int(workload["moving_entities_assigned"]), int(workload["moving_far_candidate_count"]),
		float(workload["motion_horizon_seconds"]), int(workload["simulation_ticks_executed"])
	])
	print("[render-frame] avg_fps=%s one_percent_low_fps=%s frame_ms mean=%.4f p50=%.4f p95=%.4f p99=%.4f max=%.4f" % [
		_fmt(ft["average_fps"]), _fmt(ft["one_percent_low_fps"]),
		float(fms["mean"]), float(fms["p50"]), float(fms["p95"]), float(fms["p99"]), float(fms["max"])
	])
	print("[render-cpu] cpu_frame_ms mean=%.4f p50=%.4f p95=%.4f p99=%.4f max=%.4f process_p50=%.4f render_mean=%.4f sim_mean=%.4f ticks_mean=%.2f" % [
		float(cpu["mean"]), float(cpu["p50"]), float(cpu["p95"]), float(cpu["p99"]),
		float(cpu["max"]), float(result["cpu_frame_time"]["process_to_pre_draw_ms"]["p50"]),
		float(result["cpu_frame_time"]["render_ms"]["mean"]),
		float(result["cpu_frame_time"]["simulation_cpu_ms"]["mean"]),
		float(result["cpu_frame_time"]["simulation_ticks_per_frame"]["mean"])
	])
	if bool(gpu["available"]):
		var g: Dictionary = gpu["ms"]
		print("[render-gpu] available=true gpu_ms mean=%.4f p50=%.4f p95=%.4f p99=%.4f max=%.4f all_zero=%s" % [
			float(g["mean"]), float(g["p50"]), float(g["p95"]), float(g["p99"]),
			float(g["max"]), str(bool(gpu["all_samples_zero"]))
		])
	else:
		print("[render-gpu] available=false reason=%s" % String(gpu["reason"]))
	print("[render-memory] static_bytes=%d static_delta=%d static_peak=%d video_bytes=%d video_delta=%d objects=%d nodes=%d orphans=%d" % [
		int(mem["at_measurement_end"]["static_bytes"]),
		int(mem["static_delta_bytes"]),
		int(mem["at_measurement_end"]["static_peak_bytes"]),
		int(mem["at_measurement_end"]["video_memory_bytes"]),
		int(mem["video_delta_bytes"]),
		int(mem["at_measurement_end"]["object_count"]),
		int(mem["at_measurement_end"]["node_count"]),
		int(mem["at_measurement_end"]["orphan_node_count"])
	])
	for warning in result["warnings"]:
		print("[render-warning] ", warning)
	print("[render-json] " + JSON.stringify(result))


func _print_failure(result: Dictionary) -> void:
	print("[render-failed] scenario=%s archetype=%s count=%d errors=%d" % [
		result["workload"]["scenario"], result["workload"]["archetype"],
		int(result["workload"]["entity_count"]), (result["errors"] as Array).size()
	])
	for err in result["errors"]:
		printerr("[render-error] ", err)
	print("[render-json] " + JSON.stringify(result))


func _fmt(value) -> String:
	if value == null:
		return "unavailable"
	return "%.3f" % float(value)


# ---------------------------------------------------------------------------
# Built-in verification: parity, nested transforms/materials, hidden mesh,
# bounds and active<->frozen/far transitions.
# ---------------------------------------------------------------------------

func _verify_on_activated(_index: int, _generation: int, node: Node3D) -> void:
	_verify_active_node = node


func _wait_render_frames(count: int = 3) -> void:
	for i in count:
		await process_frame
	await RenderingServer.frame_post_draw


func _run_verification() -> bool:
	print("[verify-start] built-in far-visual parity and transition checks")
	var cases := [
		["single", load("res://Wanderer.tscn") as PackedScene],
		["multi", FarCases.make_multi_mesh_scene()],
		["nested_transform", FarCases.make_nested_transform_scene()],
		["large_offset_bounds", FarCases.make_large_offset_scene()],
	]
	var all_ok := true
	for entry in cases:
		var case_result: Dictionary = await _verify_case(String(entry[0]), entry[1] as PackedScene)
		var ok: bool = bool(case_result.get("ok", false))
		all_ok = all_ok and ok
		print("[verify] %s %s layers=%d/%d surfaces=%s xform_err=%.6f bounds_ok=%s transitions_ok=%s hidden_ok=%s bad_pixels=%d/%d max_delta=%d coverage=%d/%d%s" % [
			String(entry[0]), "PASS" if ok else "FAIL",
			int(case_result.get("layers", -1)), int(case_result.get("expected_layers", -1)),
			str(case_result.get("layer_surfaces", [])),
			float(case_result.get("xform_error", -1.0)),
			str(case_result.get("bounds_ok", false)),
			str(case_result.get("transitions_ok", false)),
			str(case_result.get("hidden_ok", false)),
			int(case_result.get("bad_pixels", -1)), int(case_result.get("pixels", 0)),
			int(case_result.get("max_delta", -1)),
			int(case_result.get("active_coverage", -1)), int(case_result.get("far_coverage", -1)),
			"" if ok else " reasons=" + "; ".join(case_result.get("reasons", []))
		])
	print("[verify-summary] %s" % ("PASS" if all_ok else "FAIL"))
	return all_ok


func _verify_case(label: String, scene: PackedScene) -> Dictionary:
	var reasons: Array = []
	var scene_info := _inspect_scene(scene)
	var visible_count := int(scene_info["visible_meshes"])
	var all_mesh_count := int(scene_info["all_meshes"])
	var hidden_ok := visible_count == all_mesh_count or (label == "multi" and visible_count == 2 and all_mesh_count == 3)
	if not hidden_ok:
		reasons.append("visible mesh count %d of %d unexpected" % [visible_count, all_mesh_count])

	var world := Node3D.new()
	root.add_child(world)
	_add_controlled_environment(world, Color(0.0, 0.0, 0.0, 1.0))
	var camera := Camera3D.new()
	camera.fov = 45.0
	camera.near = 0.05
	camera.far = 5000.0
	world.add_child(camera)
	camera.make_current()

	var mgr := BubbleLODManager.new()
	world.add_child(mgr)
	mgr.set_physics_process(false)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.far_visual_radius = 450.0
	mgr.spawn_budget_per_frame = 4
	mgr.pool_allow_grow = false
	mgr.register_archetype("case", scene, 1)
	_verify_active_node = null
	mgr.connect("entity_activated", Callable(self, "_verify_on_activated"))
	var handle := int(mgr.spawn("case", Vector3.ZERO, 0.7))
	if handle == 0:
		reasons.append("spawn failed")
	var spawn_stats: Dictionary = mgr.debug_stats()
	if int(spawn_stats.get("active", -1)) != 0 \
			or int(spawn_stats.get("frozen", -1)) != 1 \
			or int(spawn_stats.get("far_visual", -1)) != 0:
		reasons.append("initial state not frozen: %s" % str(spawn_stats))

	mgr.debug_set_focus(Vector3.ZERO)
	mgr.debug_force_tick(1.0 / 30.0)
	var active_node: Node3D = _verify_active_node
	if active_node == null:
		reasons.append("activation did not produce a node")
		world.free()
		return {"ok": false, "reasons": reasons}
	var active_stats: Dictionary = mgr.debug_stats()
	if int(active_stats.get("active", -1)) != 1 \
			or int(active_stats.get("far_visual", -1)) != 0:
		reasons.append("activation counts unexpected: %s" % str(active_stats))

	var active_meshes: Array = FarCases.visible_mesh_instances(active_node)
	var active_transforms: Array = []
	for node in active_meshes:
		active_transforms.append((node as MeshInstance3D).global_transform)
	var active_bounds: AABB = FarCases.world_mesh_aabb(active_node)
	var center: Vector3 = active_bounds.get_center()
	var radius: float = maxf(active_bounds.size.length() * 0.5, 0.5)
	var distance: float = radius / tan(deg_to_rad(camera.fov) * 0.5) * 1.25
	camera.look_at_from_position(center + Vector3(0.0, 0.0, distance), center, Vector3.UP)
	camera.make_current()

	await _wait_render_frames(3)
	var active_img: Image = root.get_texture().get_image()

	# Freeze into the far band without moving the entity.
	_verify_active_node = null
	mgr.debug_set_focus(Vector3(300.0, 0.0, 0.0))
	mgr.debug_force_tick(1.0 / 30.0)
	var frozen_stats: Dictionary = mgr.debug_stats()
	var transition_out_ok := int(frozen_stats.get("active", -1)) == 0 \
		and int(frozen_stats.get("frozen", -1)) == 1 \
		and int(frozen_stats.get("far_visual", -1)) == 1
	if not transition_out_ok:
		reasons.append("active->frozen/far transition failed: %s" % str(frozen_stats))
	await _wait_render_frames(3)
	var far_img: Image = root.get_texture().get_image()

	var far_nodes: Array = []
	for child in mgr.get_children():
		if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
			far_nodes.append(child)
	var layers := far_nodes.size()
	if layers != active_meshes.size():
		reasons.append("far layer count %d != active visible meshes %d" % [layers, active_meshes.size()])
	var layer_surfaces: Array = []
	var xform_error := 0.0
	var bounds_ok := true
	for layer_idx in mini(far_nodes.size(), active_meshes.size()):
		var far_node := far_nodes[layer_idx] as MultiMeshInstance3D
		var mm: MultiMesh = far_node.multimesh
		if mm == null or mm.mesh == null:
			reasons.append("layer %d missing MultiMesh/mesh" % layer_idx)
			bounds_ok = false
			continue
		layer_surfaces.append(mm.mesh.get_surface_count())
		if mm.visible_instance_count != 1 or mm.instance_count < 1:
			reasons.append("layer %d visible_instance_count=%d instance_count=%d" % [
				layer_idx, mm.visible_instance_count, mm.instance_count
			])
			continue
		var far_xform: Transform3D = mm.get_instance_transform(0)
		var expected: Transform3D = active_transforms[layer_idx]
		xform_error = maxf(xform_error, far_xform.origin.distance_to(expected.origin))
		xform_error = maxf(xform_error, far_xform.basis.x.distance_to(expected.basis.x))
		xform_error = maxf(xform_error, far_xform.basis.y.distance_to(expected.basis.y))
		xform_error = maxf(xform_error, far_xform.basis.z.distance_to(expected.basis.z))
		if not _xform_close(far_xform, expected, 0.003):
			reasons.append("layer %d transform mismatch" % layer_idx)
		var far_aabb: AABB = mm.get_custom_aabb()
		var active_mesh := active_meshes[layer_idx] as MeshInstance3D
		if active_mesh.mesh.get_surface_count() != mm.mesh.get_surface_count():
			reasons.append("layer %d surface count changed" % layer_idx)
		for corner in FarCases.aabb_corners(active_mesh.mesh.get_aabb()):
			var point: Vector3 = expected * corner
			if not _aabb_contains_point(far_aabb, point, 0.03):
				bounds_ok = false
		if not bounds_ok:
			reasons.append("layer %d custom AABB misses transformed mesh corners" % layer_idx)

	# Reactivation must clear the far band and restore an active node.
	_verify_active_node = null
	mgr.debug_set_focus(Vector3.ZERO)
	mgr.debug_force_tick(1.0 / 30.0)
	var reactivated_stats: Dictionary = mgr.debug_stats()
	var transition_back_ok := int(reactivated_stats.get("active", -1)) == 1 \
		and int(reactivated_stats.get("far_visual", -1)) == 0
	if not transition_back_ok:
		reasons.append("frozen/far->active transition failed: %s" % str(reactivated_stats))

	var metrics := _compare_images(active_img, far_img)
	if metrics.has("error"):
		reasons.append(String(metrics["error"]))
	else:
		var pixels := int(metrics["pixels"])
		var bad := int(metrics["bad_pixels"])
		var active_cov := int(metrics["active_coverage"])
		var far_cov := int(metrics["far_coverage"])
		if active_img.get_size() != far_img.get_size():
			reasons.append("capture sizes differ")
		if active_cov < int(pixels * 0.005) or far_cov < int(pixels * 0.005):
			reasons.append("coverage too low (active=%d far=%d)" % [active_cov, far_cov])
		if absi(active_cov - far_cov) > int(pixels * 0.004):
			reasons.append("coverage differs (active=%d far=%d)" % [active_cov, far_cov])
		if bad > int(pixels * 0.004):
			reasons.append("pixel mismatch: %d/%d pixels differ" % [bad, pixels])
	if not layers_surfaces_match(layer_surfaces, active_meshes):
		reasons.append("layer surface counts %s do not match active meshes" % str(layer_surfaces))

	_verify_active_node = null
	root.remove_child(world)
	world.free()
	return {
		"ok": reasons.is_empty(),
		"reasons": reasons,
		"layers": layers,
		"expected_layers": active_meshes.size(),
		"layer_surfaces": layer_surfaces,
		"xform_error": xform_error,
		"bounds_ok": bounds_ok,
		"transitions_ok": transition_out_ok and transition_back_ok,
		"hidden_ok": hidden_ok,
		"pixels": int(metrics.get("pixels", 0)),
		"bad_pixels": int(metrics.get("bad_pixels", -1)),
		"max_delta": int(metrics.get("max_delta", -1)),
		"active_coverage": int(metrics.get("active_coverage", -1)),
		"far_coverage": int(metrics.get("far_coverage", -1)),
	}


func layers_surfaces_match(layer_surfaces: Array, active_meshes: Array) -> bool:
	if layer_surfaces.size() != active_meshes.size():
		return false
	for i in layer_surfaces.size():
		var mi := active_meshes[i] as MeshInstance3D
		if mi.mesh == null or int(layer_surfaces[i]) != mi.mesh.get_surface_count():
			return false
	return true


func _xform_close(a: Transform3D, b: Transform3D, eps: float) -> bool:
	if a.origin.distance_to(b.origin) > eps:
		return false
	return (
		a.basis.x.distance_to(b.basis.x) <= eps
		and a.basis.y.distance_to(b.basis.y) <= eps
		and a.basis.z.distance_to(b.basis.z) <= eps
	)


func _aabb_contains_point(bounds: AABB, point: Vector3, eps: float) -> bool:
	var minimum := bounds.position - Vector3.ONE * eps
	var maximum := bounds.position + bounds.size + Vector3.ONE * eps
	return (
		point.x >= minimum.x and point.x <= maximum.x
		and point.y >= minimum.y and point.y <= maximum.y
		and point.z >= minimum.z and point.z <= maximum.z
	)


func _compare_images(active_img: Image, far_img: Image) -> Dictionary:
	if active_img.is_empty() or far_img.is_empty():
		return {"error": "empty viewport capture"}
	if active_img.get_size() != far_img.get_size():
		return {"error": "image sizes differ: %s vs %s" % [active_img.get_size(), far_img.get_size()]}
	var img_a := active_img.duplicate() as Image
	var img_b := far_img.duplicate() as Image
	if img_a.is_compressed() or img_a.get_format() != Image.FORMAT_RGBA8:
		img_a.convert(Image.FORMAT_RGBA8)
	if img_b.is_compressed() or img_b.get_format() != Image.FORMAT_RGBA8:
		img_b.convert(Image.FORMAT_RGBA8)
	var data_a := img_a.get_data()
	var data_b := img_b.get_data()
	var pixels := active_img.get_width() * active_img.get_height()
	var bad_pixels := 0
	var max_delta := 0
	var active_coverage := 0
	var far_coverage := 0
	if data_a.size() != data_b.size() or data_a.size() != pixels * 4:
		return {"error": "unexpected image layout: fmt=%d/%d bytes=%d/%d pixels=%d" % [
			active_img.get_format(), far_img.get_format(), data_a.size(), data_b.size(), pixels
		]}
	for p in pixels:
		var i := p * 4
		var ar: int = data_a[i]
		var ag: int = data_a[i + 1]
		var ab: int = data_a[i + 2]
		var br: int = data_b[i]
		var bg: int = data_b[i + 1]
		var bb: int = data_b[i + 2]
		if maxi(ar, maxi(ag, ab)) > 12:
			active_coverage += 1
		if maxi(br, maxi(bg, bb)) > 12:
			far_coverage += 1
		var delta: int = absi(ar - br)
		delta = maxi(delta, absi(ag - bg))
		delta = maxi(delta, absi(ab - bb))
		if delta > max_delta:
			max_delta = delta
		if delta > 8:
			bad_pixels += 1
	return {
		"pixels": pixels,
		"bad_pixels": bad_pixels,
		"max_delta": max_delta,
		"active_coverage": active_coverage,
		"far_coverage": far_coverage,
	}
