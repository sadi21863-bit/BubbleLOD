extends SceneTree
## Windowed parity verification for far-band dirty tracking (Phase 2B-3).
##
## For each case, entities are simulated for several ticks (including clean
## ticks, sparse/all-moving incremental updates and clean-tick external layer
## deletion). The far layers are then compared against an active reference
## scene built from the same scene/proxy material rules and the current slot
## transforms: exact MultiMesh instance transforms, custom AABB containment,
## static-entry preservation checks and a pixel comparison against the active
## reference.
##
## Needs a real rendering context (not --headless):
##   godot --path demo --rendering-method forward_plus --resolution 1280x720 \
##     --audio-driver Dummy --script res://test/far_dirty_parity.gd
##
## Optional: -- --out-dir=<absolute directory> saves PNGs.

const FarCases = preload("res://test/far_visual_cases.gd")
const ProxyCases = preload("res://test/far_proxy_cases.gd")

var _out_dir := ""


func _wait_render_frames(count: int = 3) -> void:
	for _i in count:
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
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45.0, -30.0, 0.0)
	sun.light_energy = 1.2
	sun.light_color = Color(1.0, 1.0, 1.0)
	sun.shadow_enabled = false
	world.add_child(sun)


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
	for p in pixels:
		var i := p * 4
		var ar := data_a[i]
		var ag := data_a[i + 1]
		var ab := data_a[i + 2]
		var br := data_b[i]
		var bg := data_b[i + 1]
		var bb := data_b[i + 2]
		if maxi(ar, maxi(ag, ab)) > 12:
			ref_coverage += 1
		if maxi(br, maxi(bg, bb)) > 12:
			far_coverage += 1
		var delta := absi(ar - br)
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


func _visible_meshes(node: Node, result: Array) -> void:
	if node is Node3D and not (node as Node3D).is_visible():
		return
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		result.append(node)
	for child in node.get_children():
		_visible_meshes(child, result)


func _relative_layer_transform(mesh_node: Node3D, root: Node3D) -> Transform3D:
	var xform := Transform3D()
	var current: Node = mesh_node
	while current != null and current != root:
		if current is Node3D:
			xform = (current as Node3D).transform * xform
		current = current.get_parent()
	return xform


## Returns a fresh scene instance with proxy meshes/material rules applied (same
## expected proxy reference rules as far_proxy_parity.gd) plus layer metadata.
func _build_reference_scene(scene: PackedScene, proxies: Dictionary, root_xform: Transform3D) -> Dictionary:
	var inst := scene.instantiate() as Node3D
	var visible: Array = []
	_visible_meshes(inst, visible)
	var layers: Array = []
	for entry in visible:
		var mi := entry as MeshInstance3D
		var path: NodePath = inst.get_path_to(mi)
		var source_mesh: Mesh = mi.mesh
		var source_materials: Array = []
		for s in source_mesh.get_surface_count():
			source_materials.append(mi.get_active_material(s))
		var overlay: Material = mi.material_overlay
		var layer_transform := _relative_layer_transform(mi, inst)
		var proxy_mesh: Mesh = proxies.get(path, null) as Mesh
		if proxy_mesh != null:
			var proxy_copy := proxy_mesh.duplicate() as Mesh
			for s in proxy_copy.get_surface_count():
				proxy_copy.surface_set_material(s, source_materials[s] as Material)
			mi.mesh = proxy_copy
			mi.material_override = null
			for s in proxy_copy.get_surface_count():
				mi.set_surface_override_material(s, null)
		var final_mesh: Mesh = mi.mesh
		layers.append({
			"transform": layer_transform,
			"local_bounds": final_mesh.get_aabb(),
			"mesh": final_mesh,
			"overlay": overlay,
		})
	inst.transform = root_xform
	return {"instance": inst, "layers": layers}


func _aabb_contains_point(bounds: AABB, point: Vector3, eps: float = 0.05) -> bool:
	var minimum := bounds.position - Vector3.ONE * eps
	var maximum := bounds.position + bounds.size + Vector3.ONE * eps
	return (
		point.x >= minimum.x and point.x <= maximum.x
		and point.y >= minimum.y and point.y <= maximum.y
		and point.z >= minimum.z and point.z <= maximum.z
	)


func _xform_close(a: Transform3D, b: Transform3D, eps: float = 0.01) -> bool:
	if a.origin.distance_to(b.origin) > eps:
		return false
	return (
		a.basis.x.distance_to(b.basis.x) <= eps
		and a.basis.y.distance_to(b.basis.y) <= eps
		and a.basis.z.distance_to(b.basis.z) <= eps
	)


func _run_case(case_name: String, scene: PackedScene, proxies: Dictionary,
		entities: Array, velocity_indices: Array, ticks: int, delete_layer_clean: bool) -> bool:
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

	# Probe baseline transform/yaw and layer transforms for expected math.
	var probe := scene.instantiate() as Node3D
	var baseline: Transform3D = probe.transform
	var baseline_yaw: float = baseline.basis.get_euler().y
	probe.free()
	# Exact layer local transforms from a reference instance (proxies don't
	# change source layer transforms; local bounds come from final proxy mesh).
	var probe_ref := _build_reference_scene(scene, proxies, Transform3D())
	var probe_layers: Array = probe_ref["layers"]
	(probe_ref["instance"] as Node3D).free()

	var mgr := BubbleLODManager.new()
	world.add_child(mgr)
	mgr.activate_radius = 0.0
	mgr.deactivate_radius = 0.0
	mgr.spawn_budget_per_frame = 64
	mgr.far_visual_radius = 20.0
	mgr.pool_allow_grow = false
	mgr.register_archetype("case", scene, 0, proxies)
	var spawn_entries: Array = []
	for idx in entities.size():
		var entry: Array = entities[idx]
		var pos: Vector3 = entry[0]
		var yaw: float = entry[1]
		var moving := velocity_indices.has(idx)
		var handle := int(mgr.spawn("case", pos, yaw))
		if handle == 0:
			reasons.append("spawn failed")
		if moving:
			mgr.set_entity_velocity(handle, entry[2] if entry.size() > 2 else Vector3.ZERO)
		spawn_entries.append({"handle": handle, "yaw": yaw, "moving": moving})
	mgr.debug_set_focus(Vector3.ZERO)
	mgr.debug_force_tick(1.0 / 30.0)

	# Collect expected layer relative transforms from a clean probe scene.
	var expected_layer_xforms: Array = []
	var expected_layer_bounds: Array = []
	for layer in probe_layers:
		expected_layer_xforms.append(layer["transform"])
		expected_layer_bounds.append(layer["local_bounds"])

	var far_nodes_before: Array = []
	for child in mgr.get_children():
		if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
			far_nodes_before.append(child)
	if far_nodes_before.size() != probe_layers.size():
		reasons.append("far layer count mismatch %d vs %d" % [far_nodes_before.size(), probe_layers.size()])

	# Snapshot initial transforms to verify untouched sparse entries stay intact.
	var before_xforms: Array = []
	for node in far_nodes_before:
		var mm: MultiMesh = (node as MultiMeshInstance3D).multimesh
		var arr: Array = []
		if mm != null:
			for i in mm.visible_instance_count:
				arr.append(mm.get_instance_transform(i))
		before_xforms.append(arr)

	# Run ticks; velocities are already assigned so every simulated tick after
	# setup exercises incremental dirty paths (and clean ticks when no velocity).
	for _i in ticks:
		mgr.debug_force_tick(1.0 / 30.0)

	var current_nodes: Array = []
	for child in mgr.get_children():
		if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
			current_nodes.append(child)
	var deleted_ok := true
	if delete_layer_clean:
		# Clean tick with no velocity for one tick, then delete layer while clean.
		for node in current_nodes:
			(node as MultiMeshInstance3D).free()
		mgr.debug_force_tick(1.0 / 30.0)
		current_nodes = []
		for child in mgr.get_children():
			if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
				current_nodes.append(child)
		deleted_ok = current_nodes.size() == probe_layers.size()
		if not deleted_ok:
			reasons.append("far layer not recreated after clean-tick external deletion")

	# Build current expected entities from current sim positions and initial yaw.
	var expected_entities: Array = []
	var ref_container := Node3D.new()
	ref_container.name = "Reference"
	world.add_child(ref_container)
	var bounds := AABB()
	var have_bounds := false
	# SimState free-list allocation makes far_indices order slot-index ascending,
	# which can differ from spawn order; sort expectations by slot index.
	var slot_entries: Dictionary = {}
	for entry in spawn_entries:
		var handle: int = int(entry["handle"])
		slot_entries[handle & 0xFFFFFFFF] = entry
	var sorted_slots: Array = slot_entries.keys()
	sorted_slots.sort()
	for slot_key in sorted_slots:
		var entry: Dictionary = slot_entries[slot_key]
		var handle: int = int(entry["handle"])
		var state: Dictionary = mgr.get_state(handle)
		var pos: Vector3 = state.get("position", Vector3.ZERO)
		var yaw: float = float(entry["yaw"])
		var root_basis: Basis = baseline.basis.rotated(Vector3.UP, yaw - baseline_yaw)
		var root_xform := Transform3D(root_basis, pos)
		expected_entities.append({"position": pos, "xform": root_xform, "moving": bool(entry["moving"])})
		var built := _build_reference_scene(scene, proxies, root_xform)
		var inst := built["instance"] as Node3D
		ref_container.add_child(inst)
		var ref_layers: Array = built["layers"]
		for li in ref_layers.size():
			var layer: Dictionary = ref_layers[li]
			var lbounds: AABB = layer["local_bounds"]
			for corner in FarCases.aabb_corners(lbounds):
				var point: Vector3 = root_xform * (layer["transform"] as Transform3D) * corner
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

	# Verify actual MultiMesh instance transforms and conservative AABB corners.
	var xform_error := 0.0
	var bounds_ok := true
	var static_unchanged_ok := true
	var transforms_checked := 0
	var expected_count := entities.size()
	if current_nodes.size() != probe_layers.size():
		reasons.append("final far layer count mismatch %d vs %d" % [current_nodes.size(), probe_layers.size()])
	for layer_idx in mini(current_nodes.size(), probe_layers.size()):
		var node := current_nodes[layer_idx] as MultiMeshInstance3D
		var mm: MultiMesh = node.multimesh
		if mm == null or mm.visible_instance_count != expected_count:
			reasons.append("layer %d visible count mismatch" % layer_idx)
			continue
		var far_aabb: AABB = mm.get_custom_aabb()
		var layer_xform: Transform3D = expected_layer_xforms[layer_idx]
		var layer_bounds: AABB = expected_layer_bounds[layer_idx]
		for i in expected_count:
			var expected_xform: Transform3D = (expected_entities[i]["xform"] as Transform3D) * layer_xform
			var actual_xform: Transform3D = mm.get_instance_transform(i)
			var delta := actual_xform.origin.distance_to(expected_xform.origin)
			delta = maxf(delta, actual_xform.basis.x.distance_to(expected_xform.basis.x))
			delta = maxf(delta, actual_xform.basis.y.distance_to(expected_xform.basis.y))
			delta = maxf(delta, actual_xform.basis.z.distance_to(expected_xform.basis.z))
			xform_error = maxf(xform_error, delta)
			if not _xform_close(actual_xform, expected_xform, 0.01):
				reasons.append("layer %d instance %d transform mismatch" % [layer_idx, i])
			transforms_checked += 1
			for corner in FarCases.aabb_corners(layer_bounds):
				var corner_world: Vector3 = expected_xform * corner
				if not _aabb_contains_point(far_aabb, corner_world, 0.05):
					bounds_ok = false
					reasons.append("layer %d custom AABB misses instance %d corner" % [layer_idx, i])
			if layer_idx < before_xforms.size() and (before_xforms[layer_idx] as Array).size() == expected_count:
				if not bool(expected_entities[i]["moving"]):
					var before_x: Transform3D = (before_xforms[layer_idx] as Array)[i]
					if not _xform_close(actual_xform, before_x, 0.001):
						static_unchanged_ok = false
						reasons.append("layer %d static instance %d changed" % [layer_idx, i])

	# Pixel parity: hide manager far nodes, capture active expected reference,
	# restore far visibility and capture the far result.
	var previous_visibility: Array = []
	for node in current_nodes:
		var mi := node as MultiMeshInstance3D
		previous_visibility.append(mi.visible)
		mi.visible = false
	var ref_img: Image = await _capture(case_name + "_reference")
	world.remove_child(ref_container)
	ref_container.free()
	for idx in current_nodes.size():
		(current_nodes[idx] as MultiMeshInstance3D).visible = previous_visibility[idx]
	var far_img: Image = await _capture(case_name + "_far")
	var metrics := _compare_images(ref_img, far_img)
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

	var ok := reasons.is_empty() and bounds_ok and static_unchanged_ok and deleted_ok
	print(
		"FAR_DIRTY_PARITY ", case_name, (" PASS" if ok else " FAIL"),
		" layers=", current_nodes.size(), "/", probe_layers.size(),
		" entities=", expected_count,
		" transforms_checked=", transforms_checked,
		" xform_err=", snappedf(xform_error, 0.000001),
		" bounds_ok=", bounds_ok,
		" static_unchanged_ok=", static_unchanged_ok,
		" deleted_ok=", deleted_ok,
		" bad_pixels=", int(metrics.get("bad_pixels", -1)), "/", int(metrics.get("pixels", 0)),
		" max_delta=", int(metrics.get("max_delta", -1)),
		" reference_cov=", int(metrics.get("ref_coverage", -1)),
		" far_cov=", int(metrics.get("far_coverage", -1))
	)
	if not ok:
		for reason in reasons:
			print("  - ", reason)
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
	var cases: Array = [
		{
			"name": "sparse_multi_source",
			"scene": multi_scene,
			"proxies": {},
			"entities": [
				[Vector3(2.5, 0.0, 0.0), 0.3, Vector3(0.6, 0.0, 0.0)],
				[Vector3(0.0, 0.0, 2.5), 0.7, Vector3.ZERO],
				[Vector3(-2.0, 0.0, 0.0), -0.4, Vector3.ZERO],
				[Vector3(0.0, 0.0, -2.0), 1.1, Vector3.ZERO],
			],
			"velocity_indices": [0],
			"ticks": 5,
			"delete_layer_clean": false,
		},
		{
			"name": "all_moving_multi_proxy",
			"scene": multi_scene,
			"proxies": multi_proxies,
			"entities": [
				[Vector3(2.5, 0.0, 0.0), 0.3, Vector3(0.4, 0.0, 0.2)],
				[Vector3(0.0, 0.0, 2.2), 0.7, Vector3(-0.2, 0.0, -0.4)],
				[Vector3(-1.8, 0.0, 0.0), -0.4, Vector3(0.3, 0.0, 0.3)],
			],
			"velocity_indices": [0, 1, 2],
			"ticks": 5,
			"delete_layer_clean": false,
		},
		{
			"name": "clean_layer_deleted_recovery",
			"scene": FarCases.make_large_offset_scene(),
			"proxies": {},
			"entities": [
				[Vector3(5.0, 0.0, 0.0), 0.2, Vector3.ZERO],
			],
			"velocity_indices": [],
			"ticks": 2,
			"delete_layer_clean": true,
		},
	]
	var failures := 0
	for case in cases:
		var passed: bool = await _run_case(
			String(case["name"]), case["scene"] as PackedScene, case["proxies"] as Dictionary,
			case["entities"] as Array, case["velocity_indices"] as Array,
			int(case["ticks"]), bool(case["delete_layer_clean"])
		)
		if not passed:
			failures += 1
	print("FAR_DIRTY_PARITY_SUMMARY ", "PASS" if failures == 0 else "FAIL", " (", failures, " failures)")
	quit(0 if failures == 0 else 1)
