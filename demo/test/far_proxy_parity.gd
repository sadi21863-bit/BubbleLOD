extends SceneTree
## Windowed proxy-specific far-visual verification.
##
## Needs a real rendering context (do NOT pass --headless):
##   godot --path demo --rendering-method forward_plus --resolution 1280x720 \
##     --audio-driver Dummy --script res://test/far_proxy_parity.gd
##
## This is separate from far_visual_parity.gd (which keeps testing exact
## source-mesh active-vs-far parity). For each case an authored proxy map is
## registered, the entity is activated on its original source scene, and an
## active expected reference is built in the same world transform by replacing
## visible source meshes with proxy meshes carrying the source-resolved
## materials (including clearing materials when the source material is null).
## The camera is framed on that expected proxy geometry, the reference image is
## captured, the entity is frozen into the far band, and the far proxy image is
## compared with the reference. Layer transforms, proxy geometry/material use,
## custom bounds and overlay preservation are checked as well.
##
## Optional: -- --out-dir=<absolute directory> saves PNGs.

const FarCases = preload("res://test/far_visual_cases.gd")
const ProxyCases = preload("res://test/far_proxy_cases.gd")
const WIDTH := 1280
const HEIGHT := 720

var _active_node: Node3D = null
var _out_dir := ""


func _on_activated(_index: int, _generation: int, node: Node3D) -> void:
	_active_node = node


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


func _compare_images(reference_img: Image, far_img: Image) -> Dictionary:
	if reference_img.is_empty() or far_img.is_empty():
		return {"error": "empty viewport capture"}
	if reference_img.get_size() != far_img.get_size():
		return {"error": "image sizes differ"}
	var img_a := reference_img.duplicate() as Image
	var img_b := far_img.duplicate() as Image
	if img_a.get_format() != Image.FORMAT_RGBA8:
		img_a.convert(Image.FORMAT_RGBA8)
	if img_b.get_format() != Image.FORMAT_RGBA8:
		img_b.convert(Image.FORMAT_RGBA8)
	var data_a := img_a.get_data()
	var data_b := img_b.get_data()
	var pixels := img_a.get_width() * img_a.get_height()
	var bad_pixels := 0
	var max_delta := 0
	var ref_coverage := 0
	var far_coverage := 0
	if data_a.size() != data_b.size() or data_a.size() != pixels * 4:
		return {"error": "unexpected image layout"}
	for p in pixels:
		var i := p * 4
		var ar: int = data_a[i]
		var ag: int = data_a[i + 1]
		var ab: int = data_a[i + 2]
		var br: int = data_b[i]
		var bg: int = data_b[i + 1]
		var bb: int = data_b[i + 2]
		if maxi(ar, maxi(ag, ab)) > 20:
			ref_coverage += 1
		if maxi(br, maxi(bg, bb)) > 20:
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
		"ref_coverage": ref_coverage,
		"far_coverage": far_coverage,
	}


func _wait_render_frames(count: int = 3) -> void:
	for i in count:
		await process_frame
	await RenderingServer.frame_post_draw


func _capture(file_name: String) -> Image:
	await _wait_render_frames(3)
	var image: Image = root.get_texture().get_image()
	if not _out_dir.is_empty() and not image.is_empty():
		image.save_png(_out_dir.path_join(file_name + ".png"))
	return image


func _add_environment(world: Node3D) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.005, 0.005, 0.01, 1.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1.0, 1.0, 1.0)
	env.ambient_light_energy = 1.0
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = false
	env.fog_enabled = false
	env.ssao_enabled = false
	env.ssil_enabled = false
	env.sdfgi_enabled = false
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	world.add_child(world_env)
	# Ambient alone leaves the default lit material too dark on some backends;
	# an explicit shadowless sun keeps the null-material case visible without
	# affecting unshaded materials.
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45.0, -30.0, 0.0)
	sun.light_energy = 1.2
	sun.light_color = Color(1.0, 1.0, 1.0)
	sun.shadow_enabled = false
	world.add_child(sun)


## Builds an active reference root at the manager entity's world transform with
## visible source meshes replaced by proxy meshes carrying source materials.
## Returns reference root plus per-visible-mesh expected info.
func _build_proxy_reference(scene: PackedScene, proxies: Dictionary, root_xform: Transform3D) -> Dictionary:
	var reference_root := scene.instantiate() as Node3D
	var source_visible: Array = FarCases.visible_mesh_instances(reference_root)
	var source_meshes: Array = []
	var source_nodes: Array = []
	var source_paths: Array = []
	for entry in source_visible:
		var mi := entry as MeshInstance3D
		source_nodes.append(mi)
		source_meshes.append(mi.mesh)
		source_paths.append(reference_root.get_path_to(mi))
	reference_root.transform = root_xform
	var expected: Array = []
	for i in source_nodes.size():
		var mi := source_nodes[i] as MeshInstance3D
		var path: NodePath = source_paths[i]
		var source_mesh: Mesh = source_meshes[i]
		var proxy_mesh: Mesh = proxies.get(path, null) as Mesh
		var rendered_mesh: Mesh = source_mesh
		if proxy_mesh != null:
			# Source active materials are resolved before replacing the mesh.
			var source_materials: Array = []
			for s in source_mesh.get_surface_count():
				source_materials.append(mi.get_active_material(s))
			var proxy_copy := proxy_mesh.duplicate() as Mesh
			for s in proxy_copy.get_surface_count():
				proxy_copy.surface_set_material(s, source_materials[s] as Material)
			mi.mesh = proxy_copy
			mi.material_override = null
			for s in proxy_copy.get_surface_count():
				mi.set_surface_override_material(s, null)
			rendered_mesh = proxy_copy
		var effective_materials: Array = []
		for s in rendered_mesh.get_surface_count():
			effective_materials.append(mi.get_active_material(s))
		expected.append({
			"path": path,
			"source_mesh": source_mesh,
			"proxy_mesh": proxy_mesh,
			"mesh": rendered_mesh,
			"node": mi,
			"materials": effective_materials,
			"overlay": mi.material_overlay,
		})
	return {
		"root": reference_root,
		"source_visible": source_visible,
		"source_meshes": source_meshes,
		"expected": expected,
	}


func _collect_all_meshes(node: Node, result: Array) -> void:
	if node is MeshInstance3D:
		result.append(node)
	for child in node.get_children():
		_collect_all_meshes(child, result)


func _run_case(case_name: String, scene: PackedScene, proxies: Dictionary) -> bool:
	var reasons: Array = []
	var world := Node3D.new()
	root.add_child(world)
	_add_environment(world)
	var camera := Camera3D.new()
	camera.fov = 45.0
	camera.near = 0.05
	camera.far = 5000.0
	world.add_child(camera)
	camera.make_current()

	var scene_probe := scene.instantiate()
	var source_all_meshes: Array = []
	_collect_all_meshes(scene_probe, source_all_meshes)
	var source_visible_count: int = FarCases.visible_mesh_instances(scene_probe).size()
	var source_all_count: int = source_all_meshes.size()
	scene_probe.free()

	var mgr := BubbleLODManager.new()
	world.add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.far_visual_radius = 450.0
	mgr.spawn_budget_per_frame = 4
	mgr.pool_allow_grow = false
	mgr.register_archetype("case", scene, 1, proxies)
	mgr.connect("entity_activated", Callable(self, "_on_activated"))
	_active_node = null
	var handle := int(mgr.spawn("case", Vector3.ZERO, 0.7))
	mgr.debug_set_focus(Vector3.ZERO)
	mgr.debug_force_tick(1.0 / 30.0)
	var active_node: Node3D = _active_node
	if handle == 0 or active_node == null:
		reasons.append("activation did not produce a node")
		root.remove_child(world)
		world.free()
		return false
	var active_root_xform: Transform3D = active_node.global_transform

	# Build active expected proxy reference at the same world transform.
	var reference := _build_proxy_reference(scene, proxies, active_root_xform)
	var reference_root := reference["root"] as Node3D
	world.add_child(reference_root)
	var expected: Array = reference["expected"]
	var source_visible_nodes: Array = reference["source_visible"]
	var source_meshes: Array = reference["source_meshes"]
	if expected.size() != source_visible_count:
		reasons.append("expected proxy mesh count mismatch")
	# Frame the camera on the expected proxy geometry bounds.
	var ref_meshes_after: Array = FarCases.visible_mesh_instances(reference_root)
	var bounds := AABB()
	var have_bounds := false
	for entry in ref_meshes_after:
		var mi := entry as MeshInstance3D
		for corner in FarCases.aabb_corners(mi.mesh.get_aabb()):
			var point: Vector3 = mi.global_transform * corner
			if not have_bounds:
				bounds = AABB(point, Vector3.ZERO)
				have_bounds = true
			else:
				bounds = FarCases.include_point(bounds, point)
	var center: Vector3 = bounds.get_center()
	var radius: float = maxf(bounds.size.length() * 0.5, 0.5)
	var distance: float = radius / tan(deg_to_rad(camera.fov) * 0.5) * 1.25
	camera.look_at_from_position(center + Vector3(0.0, 0.0, distance), center, Vector3.UP)
	camera.make_current()
	# Expected per-layer info from the reference scene.
	var ref_meshes: Array = FarCases.visible_mesh_instances(reference_root)
	var expected_transforms: Array = []
	var expected_materials: Array = []
	var expected_overlays: Array = []
	var expected_meshes: Array = []
	for i in ref_meshes.size():
		var mi := ref_meshes[i] as MeshInstance3D
		expected_transforms.append(mi.global_transform)
		expected_meshes.append(mi.mesh)
		var mats: Array = []
		for s in mi.mesh.get_surface_count():
			mats.append(mi.get_active_material(s))
		expected_materials.append(mats)
		expected_overlays.append(mi.material_overlay)

	# Hide the manager's active source node so only the expected proxy
	# reference contributes to the reference capture.
	active_node.visible = false

	var reference_img: Image = await _capture(case_name + "_reference")
	world.remove_child(reference_root)
	reference_root.free()
	# Keep only the manager's active source node visible while it is active;
	# hide it during the reference capture to avoid contaminating the image.
	active_node.visible = true

	# Freeze the manager entity into the far band without moving it.
	_active_node = null
	mgr.debug_set_focus(Vector3(300.0, 0.0, 0.0))
	mgr.debug_force_tick(1.0 / 30.0)
	var far_img: Image = await _capture(case_name + "_far")

	var far_nodes: Array = []
	for child in mgr.get_children():
		if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
			far_nodes.append(child)
	var layers_ok := far_nodes.size() == source_visible_count
	if not layers_ok:
		reasons.append("far layers %d != visible source meshes %d" % [far_nodes.size(), source_visible_count])
	var proxy_usage_ok := true
	var transforms_ok := true
	var bounds_ok := true
	var overlays_ok := true
	var materials_ok := true
	var max_xform_error := 0.0
	var proxy_used_count := 0
	var fallback_count := 0
	for layer_idx in mini(far_nodes.size(), expected.size()):
		var far_node := far_nodes[layer_idx] as MultiMeshInstance3D
		var mm: MultiMesh = far_node.multimesh
		if mm == null or mm.mesh == null or mm.visible_instance_count != 1:
			reasons.append("layer %d has no single visible instance" % layer_idx)
			proxy_usage_ok = false
			continue
		var far_xform: Transform3D = mm.get_instance_transform(0)
		var exp_xform: Transform3D = expected_transforms[layer_idx]
		max_xform_error = maxf(max_xform_error, far_xform.origin.distance_to(exp_xform.origin))
		max_xform_error = maxf(max_xform_error, far_xform.basis.x.distance_to(exp_xform.basis.x))
		max_xform_error = maxf(max_xform_error, far_xform.basis.y.distance_to(exp_xform.basis.y))
		max_xform_error = maxf(max_xform_error, far_xform.basis.z.distance_to(exp_xform.basis.z))
		if not _xform_close(far_xform, exp_xform, 0.003):
			transforms_ok = false
			reasons.append("layer %d transform mismatch" % layer_idx)
		var far_aabb: AABB = mm.get_custom_aabb()
		for corner in FarCases.aabb_corners(mm.mesh.get_aabb()):
			if not _aabb_contains_point(far_aabb, exp_xform * corner, 0.03):
				bounds_ok = false
				reasons.append("layer %d custom AABB misses proxy corners" % layer_idx)
		var exp_info: Dictionary = expected[layer_idx]
		var exp_mesh: Mesh = expected_meshes[layer_idx]
		if mm.mesh.get_surface_count() != exp_mesh.get_surface_count():
			proxy_usage_ok = false
			reasons.append("layer %d surface count mismatch" % layer_idx)
		var exp_mats: Array = expected_materials[layer_idx]
		for s in mini(exp_mats.size(), mm.mesh.get_surface_count()):
			var effective: Material = far_node.material_override
			if effective == null:
				effective = mm.mesh.surface_get_material(s)
			if effective != exp_mats[s]:
				materials_ok = false
				reasons.append("layer %d surface %d material mismatch" % [layer_idx, s])
		if far_node.material_overlay != expected_overlays[layer_idx]:
			overlays_ok = false
			reasons.append("layer %d material_overlay mismatch" % layer_idx)
		var proxy_mesh: Mesh = exp_info["proxy_mesh"]
		var source_mesh: Mesh = exp_info["source_mesh"]
		if proxy_mesh != null:
			proxy_used_count += 1
			if mm.mesh == source_mesh:
				proxy_usage_ok = false
				reasons.append("layer %d still uses source mesh instead of proxy" % layer_idx)
			if mm.mesh.get_faces().size() != proxy_mesh.get_faces().size():
				proxy_usage_ok = false
				reasons.append("layer %d proxy face count mismatch" % layer_idx)
			if source_mesh.get_faces().size() == 0:
				proxy_usage_ok = false
		else:
			fallback_count += 1
			if mm.mesh != source_mesh:
				proxy_usage_ok = false
				reasons.append("layer %d fallback did not reuse source mesh" % layer_idx)
		if far_node.material_override != null:
			# Material override is valid the same way reference materials are
			# resolved; effective material check above already compared them.
			pass

	var metrics := _compare_images(reference_img, far_img)
	if metrics.has("error"):
		reasons.append(String(metrics["error"]))
	else:
		var pixels := int(metrics["pixels"])
		var bad := int(metrics["bad_pixels"])
		var ref_cov := int(metrics["ref_coverage"])
		var far_cov := int(metrics["far_coverage"])
		if ref_cov < int(pixels * 0.005) or far_cov < int(pixels * 0.005):
			reasons.append("coverage too low (reference=%d far=%d)" % [ref_cov, far_cov])
		if absi(ref_cov - far_cov) > int(pixels * 0.004):
			reasons.append("coverage differs (reference=%d far=%d)" % [ref_cov, far_cov])
		if bad > int(pixels * 0.004):
			reasons.append("pixel mismatch: %d/%d pixels differ" % [bad, pixels])

	var ok := reasons.is_empty() and layers_ok and proxy_usage_ok and transforms_ok \
		and bounds_ok and overlays_ok and materials_ok and expected.size() == ref_meshes.size()
	if expected.size() != ref_meshes.size():
		reasons.append("reference mesh count changed after proxy replacement")
	print(
		"FAR_PROXY_PARITY ", case_name, (" PASS" if ok else " FAIL"),
		" layers=", far_nodes.size(), "/", source_visible_count,
		" source_meshes=", source_visible_count, "/", source_all_count,
		" proxy_layers=", proxy_used_count, " fallback_layers=", fallback_count,
		" xform_err=", snappedf(max_xform_error, 0.000001),
		" bounds_ok=", bounds_ok,
		" materials_ok=", materials_ok,
		" overlays_ok=", overlays_ok,
		" proxy_used_ok=", proxy_usage_ok,
		" bad_pixels=", int(metrics.get("bad_pixels", -1)), "/", int(metrics.get("pixels", 0)),
		" max_delta=", int(metrics.get("max_delta", -1)),
		" reference_cov=", int(metrics.get("ref_coverage", -1)),
		" far_cov=", int(metrics.get("far_coverage", -1))
	)
	if not ok:
		for reason in reasons:
			print("  - ", reason)

	_active_node = null
	root.remove_child(world)
	world.free()
	return ok


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out-dir="):
			_out_dir = arg.substr(10)
	if not _out_dir.is_empty():
		DirAccess.make_dir_recursive_absolute(_out_dir)
	await process_frame
	RenderingServer.set_default_clear_color(Color(0.005, 0.005, 0.01, 1.0))

	var multi_scene := FarCases.make_multi_mesh_scene()
	var multi_proxies := ProxyCases.benchmark_proxy_map("multi")
	var multi_sphere_proxy: Mesh = multi_proxies[NodePath("OverriddenSphere")]
	var partial_proxies := { NodePath("OverriddenSphere"): multi_sphere_proxy }
	var cases: Array = [
		["single_proxy", FarCases.make_large_offset_scene(), ProxyCases.make_bounds_proxy_map()],
		["nested_proxy", FarCases.make_nested_transform_scene(), ProxyCases.nested_proxy_map()],
		["multi_proxy", multi_scene, multi_proxies],
		["partial_proxy", FarCases.make_multi_mesh_scene(), partial_proxies],
		["root_proxy", ProxyCases.make_root_mesh_scene(), ProxyCases.root_proxy_map()],
		["overlay_proxy", ProxyCases.make_overlay_scene(), ProxyCases.overlay_proxy_map()],
		["null_material_proxy", ProxyCases.make_null_material_scene(), {
			NodePath("NoMaterialMesh"): ProxyCases.null_material_proxy(),
		}],
	]
	var failures := 0
	for entry in cases:
		var passed: bool = await _run_case(entry[0] as String, entry[1] as PackedScene, entry[2] as Dictionary)
		if not passed:
			failures += 1
	print("FAR_PROXY_PARITY_SUMMARY ", "PASS" if failures == 0 else "FAIL", " (", failures, " failures)")
	quit(0 if failures == 0 else 1)
