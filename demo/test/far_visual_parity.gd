extends SceneTree
## Windowed far-visual parity check for P1-1/P1-2.
##
## Needs a real rendering context (do NOT pass --headless):
##   godot --path demo --rendering-driver opengl3 --resolution 480x360 \
##     --audio-driver Dummy --script res://test/far_visual_parity.gd
##
## Each case renders the same entity as an active Node3D and then as a
## far-band MultiMesh at the identical world position. It checks layer
## transforms, mesh-extent custom AABBs, and a pixel comparison of the two
## viewport captures. Optional: -- --out-dir=<absolute directory> saves PNGs.

const FarCases = preload("res://test/far_visual_cases.gd")
const WIDTH := 480
const HEIGHT := 360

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


func _compare_images(active_img: Image, far_img: Image) -> Dictionary:
	var data_a := active_img.get_data()
	var data_b := far_img.get_data()
	var pixels := active_img.get_width() * active_img.get_height()
	var bad_pixels := 0
	var max_delta := 0
	var active_coverage := 0
	var far_coverage := 0
	if data_a.size() != data_b.size() or data_a.size() != pixels * 4:
		return {"error": "unexpected image layout"}
	for p in pixels:
		var i: int = p * 4
		var ar: int = data_a[i]
		var ag: int = data_a[i + 1]
		var ab: int = data_a[i + 2]
		var br: int = data_b[i]
		var bg: int = data_b[i + 1]
		var bb: int = data_b[i + 2]
		if max(ar, max(ag, ab)) > 12:
			active_coverage += 1
		if max(br, max(bg, bb)) > 12:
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


func _wait_for_frame() -> void:
	await process_frame
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw


func _capture(file_name: String) -> Image:
	await _wait_for_frame()
	var image: Image = root.get_texture().get_image()
	if not _out_dir.is_empty() and not image.is_empty():
		image.save_png(_out_dir.path_join(file_name + ".png"))
	return image


func _run_case(case_name: String, scene: PackedScene) -> bool:
	var world := Node3D.new()
	root.add_child(world)

	var camera := Camera3D.new()
	camera.fov = 45.0
	world.add_child(camera)
	camera.make_current()

	var mgr := BubbleLODManager.new()
	world.add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.spawn_budget_per_frame = 4
	mgr.far_visual_radius = 450.0
	mgr.pool_allow_grow = false
	mgr.register_archetype("case", scene, 1)
	mgr.connect("entity_activated", Callable(self, "_on_activated"))

	_active_node = null
	var handle := int(mgr.spawn("case", Vector3.ZERO, 0.7))
	mgr.debug_set_focus(Vector3.ZERO)
	mgr.debug_force_tick(1.0 / 30.0)
	var active_node: Node3D = _active_node
	if handle == 0 or active_node == null:
		print("FAR_VISUAL_PARITY ", case_name, " FAIL: activation did not produce a node")
		root.remove_child(world)
		world.free()
		return false

	var active_meshes: Array = FarCases.visible_mesh_instances(active_node)
	var active_transforms: Array = []
	for node in active_meshes:
		active_transforms.append((node as MeshInstance3D).global_transform)

	# Frame the pre-transform mesh AABB (camera is fixed before the first capture).
	var active_bounds: AABB = FarCases.world_mesh_aabb(active_node)
	var center: Vector3 = active_bounds.get_center()
	var radius: float = max(active_bounds.size.length() * 0.5, 0.5)
	var distance: float = radius / tan(deg_to_rad(camera.fov) * 0.5) * 1.25
	camera.look_at_from_position(center + Vector3(0.0, 0.0, distance), center, Vector3.UP)

	var active_img: Image = await _capture(case_name + "_active")

	# Move the focus so the same entity freezes in the far band without moving.
	_active_node = null
	mgr.debug_set_focus(Vector3(300.0, 0.0, 0.0))
	mgr.debug_force_tick(1.0 / 30.0)
	var far_img: Image = await _capture(case_name + "_far")

	var ok := true
	var fail_reasons: Array = []

	if active_img.is_empty() or far_img.is_empty():
		ok = false
		fail_reasons.append("viewport capture was empty")
	if active_img.get_size() != Vector2i(WIDTH, HEIGHT) or not far_img.get_size() == Vector2i(WIDTH, HEIGHT):
		fail_reasons.append("unexpected viewport size %s / %s" % [active_img.get_size(), far_img.get_size()])

	var far_nodes: Array = []
	var first_node := mgr.get_node_or_null("FarVisual_case") as MultiMeshInstance3D
	if first_node != null:
		far_nodes.append(first_node)
	for i in range(2, active_meshes.size() + 1):
		var extra := mgr.get_node_or_null("FarVisual_case_%d" % i) as MultiMeshInstance3D
		if extra != null:
			far_nodes.append(extra)
	if far_nodes.size() != active_meshes.size():
		ok = false
		fail_reasons.append("expected %d far layers, found %d" % [active_meshes.size(), far_nodes.size()])

	var xform_error := 0.0
	var bounds_ok := true
	for layer in range(min(far_nodes.size(), active_meshes.size())):
		var far_node := far_nodes[layer] as MultiMeshInstance3D
		var multimesh: MultiMesh = far_node.multimesh
		if multimesh == null or multimesh.get_visible_instance_count() != 1:
			ok = false
			fail_reasons.append("layer %d has no single visible instance" % layer)
			continue
		var far_xform: Transform3D = multimesh.get_instance_transform(0)
		var active_mesh := active_meshes[layer] as MeshInstance3D
		var expected_xform: Transform3D = active_transforms[layer]
		xform_error = max(xform_error, far_xform.origin.distance_to(expected_xform.origin))
		xform_error = max(xform_error, far_xform.basis.x.distance_to(expected_xform.basis.x))
		xform_error = max(xform_error, far_xform.basis.y.distance_to(expected_xform.basis.y))
		xform_error = max(xform_error, far_xform.basis.z.distance_to(expected_xform.basis.z))
		if not _xform_close(far_xform, expected_xform, 0.003):
			ok = false
			fail_reasons.append("layer %d transform mismatch far=%s expected=%s" % [layer, far_xform, expected_xform])

		var far_aabb: AABB = multimesh.get_custom_aabb()
		var local_aabb: AABB = active_mesh.mesh.get_aabb()
		for corner in FarCases.aabb_corners(local_aabb):
			var point: Vector3 = expected_xform * corner
			if not _aabb_contains_point(far_aabb, point, 0.03):
				bounds_ok = false
		if not bounds_ok:
			ok = false
			fail_reasons.append("layer %d custom AABB misses transformed mesh corners" % layer)

	var metrics := {}
	if not active_img.is_empty() and not far_img.is_empty() and active_img.get_size() == far_img.get_size():
		metrics = _compare_images(active_img, far_img)
		if metrics.has("error"):
			ok = false
			fail_reasons.append(String(metrics["error"]))
		else:
			var pixels := int(metrics["pixels"])
			var bad := int(metrics["bad_pixels"])
			var active_cov := int(metrics["active_coverage"])
			var far_cov := int(metrics["far_coverage"])
			if active_cov < int(pixels * 0.005) or far_cov < int(pixels * 0.005):
				ok = false
				fail_reasons.append("coverage too low (active=%d far=%d)" % [active_cov, far_cov])
			if abs(active_cov - far_cov) > int(pixels * 0.004):
				ok = false
				fail_reasons.append("coverage differs (active=%d far=%d)" % [active_cov, far_cov])
			if bad > int(pixels * 0.004):
				ok = false
				fail_reasons.append("pixel mismatch: %d/%d pixels differ" % [bad, pixels])

	print(
		"FAR_VISUAL_PARITY ", case_name, (" PASS" if ok else " FAIL"),
		" layers=", far_nodes.size(), "/", active_meshes.size(),
		" xform_err=", snappedf(xform_error, 0.000001),
		" bounds_ok=", bounds_ok,
		" bad_pixels=", int(metrics.get("bad_pixels", -1)), "/", int(metrics.get("pixels", 0)),
		" max_delta=", int(metrics.get("max_delta", -1)),
		" active_cov=", int(metrics.get("active_coverage", -1)),
		" far_cov=", int(metrics.get("far_coverage", -1)),
		" bounds_case_len=", snappedf(active_bounds.size.length(), 0.001)
	)
	if not ok:
		for reason in fail_reasons:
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
	RenderingServer.set_default_clear_color(Color(0.0, 0.0, 0.0, 1.0))

	var cases := [
		["nested_transform", FarCases.make_nested_transform_scene()],
		["multi_mesh", FarCases.make_multi_mesh_scene()],
		["large_offset_bounds", FarCases.make_large_offset_scene()],
	]
	var failures := 0
	for entry in cases:
		var passed: bool = await _run_case(entry[0], entry[1])
		if not passed:
			failures += 1
	print("FAR_VISUAL_PARITY_SUMMARY ", "PASS" if failures == 0 else "FAIL", " (", failures, " failures)")
	quit(0 if failures == 0 else 1)
