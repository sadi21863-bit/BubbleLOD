extends RefCounted
## Shared archetype scenes and helpers for the far-visual tests (T23 and
## far_visual_parity.gd). All materials are unshaded so rendering parity
## isolates geometry, transforms and surface materials from lighting.

static func unshaded_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	return material


static func _quad_arrays(offset: Vector3) -> Array:
	var vertices := PackedVector3Array([
		offset + Vector3(-0.5, -0.5, 0.0),
		offset + Vector3(0.5, -0.5, 0.0),
		offset + Vector3(0.5, 0.5, 0.0),
		offset + Vector3(-0.5, -0.5, 0.0),
		offset + Vector3(0.5, 0.5, 0.0),
		offset + Vector3(-0.5, 0.5, 0.0),
	])
	var normals := PackedVector3Array()
	normals.resize(vertices.size())
	normals.fill(Vector3(0.0, 0.0, 1.0))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	return arrays


static func two_surface_mesh(left_material: Material, right_material: Material) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _quad_arrays(Vector3(-0.55, 0.0, 0.0)))
	mesh.surface_set_material(0, left_material)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _quad_arrays(Vector3(0.55, 0.0, 0.0)))
	mesh.surface_set_material(1, right_material)
	return mesh


static func _set_owner_recursive(node: Node, owner: Node) -> void:
	for child in node.get_children():
		child.owner = owner
		_set_owner_recursive(child, owner)


static func pack_scene(root: Node) -> PackedScene:
	_set_owner_recursive(root, root)
	var packed := PackedScene.new()
	var err := packed.pack(root)
	if err != OK:
		push_error("far_visual_cases: PackedScene.pack() failed with %d" % err)
	root.free()
	return packed


## Root baseline transform (pitch/roll/yaw/scale) + nested offset group +
## child mesh with local rotation/scale, two surfaces, and a per-surface
## override on surface 1.
static func make_nested_transform_scene() -> PackedScene:
	var root := Node3D.new()
	root.name = "NestedRoot"
	var root_basis := Basis.from_euler(Vector3(-0.12, 0.35, 0.08)).scaled(Vector3(1.1, 1.25, 0.9))
	root.transform = Transform3D(root_basis, Vector3.ZERO)

	var group := Node3D.new()
	group.name = "OffsetGroup"
	group.position = Vector3(0.8, 2.0, -0.4)
	group.rotation = Vector3(0.25, -0.45, 0.3)
	group.scale = Vector3(1.3, 0.85, 1.15)
	root.add_child(group)

	var leaf := MeshInstance3D.new()
	leaf.name = "Surfaces"
	leaf.position = Vector3(1.1, 2.5, 0.6)
	leaf.rotation = Vector3(-0.3, 0.55, -0.2)
	leaf.scale = Vector3(1.4, 0.9, 1.2)
	leaf.mesh = two_surface_mesh(
		unshaded_material(Color(0.95, 0.12, 0.12)),
		unshaded_material(Color(0.12, 0.85, 0.2))
	)
	leaf.set_surface_override_material(1, unshaded_material(Color(1.0, 0.88, 0.1)))
	group.add_child(leaf)
	return pack_scene(root)


## Two visible mesh children plus one hidden mesh child. The first uses a
## single instance material override; the second is a nested multi-surface
## mesh with embedded materials only. The hidden mesh must be skipped.
static func make_multi_mesh_scene() -> PackedScene:
	var root := Node3D.new()
	root.name = "MultiRoot"
	var root_basis := Basis.from_euler(Vector3(0.08, -0.22, 0.05)).scaled(Vector3(1.15, 1.15, 1.15))
	root.transform = Transform3D(root_basis, Vector3.ZERO)

	var sphere_mesh := SphereMesh.new()
	sphere_mesh.radius = 0.6
	sphere_mesh.height = 1.2
	sphere_mesh.material = unshaded_material(Color(0.1, 0.2, 0.95))
	var sphere := MeshInstance3D.new()
	sphere.name = "OverriddenSphere"
	sphere.mesh = sphere_mesh
	sphere.material_override = unshaded_material(Color(0.1, 0.9, 0.85))
	sphere.position = Vector3(-1.6, 0.6, 0.2)
	sphere.rotation = Vector3(0.3, -0.5, 0.25)
	sphere.scale = Vector3(1.2, 1.2, 1.2)
	root.add_child(sphere)

	var group := Node3D.new()
	group.name = "Group"
	group.position = Vector3(0.1, -0.3, 0.2)
	group.rotation = Vector3(-0.15, 0.25, 0.1)
	group.scale = Vector3(1.05, 0.95, 1.0)
	root.add_child(group)

	var surfaces := MeshInstance3D.new()
	surfaces.name = "EmbeddedSurfaces"
	surfaces.mesh = two_surface_mesh(
		unshaded_material(Color(0.95, 0.2, 0.75)),
		unshaded_material(Color(0.95, 0.8, 0.15))
	)
	surfaces.position = Vector3(1.6, 0.4, 0.1)
	surfaces.rotation = Vector3(-0.2, 0.4, -0.15)
	surfaces.scale = Vector3(1.1, 0.95, 1.0)
	group.add_child(surfaces)

	var hidden := MeshInstance3D.new()
	hidden.name = "HiddenMesh"
	hidden.mesh = two_surface_mesh(unshaded_material(Color.RED), unshaded_material(Color.BLUE))
	hidden.visible = false
	hidden.position = Vector3(0.0, 3.0, 0.0)
	root.add_child(hidden)
	return pack_scene(root)


## Mesh offset far above the archetype root and scaled up, so old fixed
## root-position bounds miss it while the camera frames the visible mesh.
static func make_large_offset_scene() -> PackedScene:
	var root := Node3D.new()
	root.name = "BoundsRoot"
	root.transform = Transform3D(Basis.from_euler(Vector3(0.0, 0.4, 0.0)), Vector3.ZERO)

	var quad := QuadMesh.new()
	quad.size = Vector2(2.2, 1.6)
	quad.material = unshaded_material(Color(0.95, 0.5, 0.12))
	var mesh := MeshInstance3D.new()
	mesh.name = "HugeOffset"
	mesh.mesh = quad
	mesh.position = Vector3(0.8, 11.5, 0.4)
	mesh.rotation = Vector3(0.15, -0.3, 0.2)
	mesh.scale = Vector3(2.4, 3.2, 1.0)
	root.add_child(mesh)
	return pack_scene(root)


## Visible MeshInstance3D nodes in the same depth-first, visibility-pruned
## order the extension uses for far-visual layers.
static func visible_mesh_instances(root: Node) -> Array:
	var result: Array = []
	_collect_visible_meshes(root, result)
	return result


static func _collect_visible_meshes(node: Node, result: Array) -> void:
	if node is Node3D and not (node as Node3D).is_visible():
		return
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		result.append(node)
	for child in node.get_children():
		_collect_visible_meshes(child, result)


static func aabb_corners(bounds: AABB) -> Array:
	var corners: Array = []
	for x in 2:
		for y in 2:
			for z in 2:
				corners.append(bounds.position + Vector3(
					bounds.size.x if x == 1 else 0.0,
					bounds.size.y if y == 1 else 0.0,
					bounds.size.z if z == 1 else 0.0
				))
	return corners


static func include_point(bounds: AABB, point: Vector3) -> AABB:
	var minimum: Vector3 = bounds.position
	var maximum: Vector3 = bounds.position + bounds.size
	return AABB(
		Vector3(minf(minimum.x, point.x), minf(minimum.y, point.y), minf(minimum.z, point.z)),
		Vector3(
			maxf(maximum.x, point.x) - minf(minimum.x, point.x),
			maxf(maximum.y, point.y) - minf(minimum.y, point.y),
			maxf(maximum.z, point.z) - minf(minimum.z, point.z)
		)
	)


## Union of the visible meshes' transformed mesh AABBs, in world space.
static func world_mesh_aabb(root: Node3D) -> AABB:
	var result := AABB()
	var have_bounds := false
	for node in visible_mesh_instances(root):
		var mesh_instance := node as MeshInstance3D
		var local_aabb: AABB = mesh_instance.mesh.get_aabb()
		for corner in aabb_corners(local_aabb):
			var world_corner: Vector3 = mesh_instance.global_transform * corner
			if not have_bounds:
				result = AABB(world_corner, Vector3.ZERO)
				have_bounds = true
			else:
				result = include_point(result, world_corner)
	return result
