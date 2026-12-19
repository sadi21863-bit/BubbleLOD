extends RefCounted
## Authored far-visual proxy meshes and fixtures for Phase 2B tests,
## rendered proxy verification and the rendered benchmark.
##
## Proxy meshes are authored in the corresponding source mesh's local space.
## Their embedded materials are deliberately different colours from the source
## materials so tests can prove that source-resolved materials remain
## authoritative.

const FarCases = preload("res://test/far_visual_cases.gd")


static func _triangle_arrays(points: PackedVector3Array, normal: Vector3 = Vector3(0.0, 0.0, 1.0)) -> Array:
	var normals := PackedVector3Array()
	normals.resize(points.size())
	normals.fill(normal)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_NORMAL] = normals
	return arrays


static func two_surface_triangle_proxy(left_material: Material = null, right_material: Material = null) -> ArrayMesh:
	var left := left_material
	if left == null:
		left = FarCases.unshaded_material(Color(0.1, 0.9, 0.2))
	var right := right_material
	if right == null:
		right = FarCases.unshaded_material(Color(0.9, 0.2, 0.9))
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _triangle_arrays(PackedVector3Array([
		Vector3(-1.05, -0.5, 0.0), Vector3(-1.05, 0.5, 0.0), Vector3(-0.05, -0.5, 0.0),
	])))
	mesh.surface_set_material(0, left)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _triangle_arrays(PackedVector3Array([
		Vector3(0.05, -0.5, 0.0), Vector3(0.05, 0.5, 0.0), Vector3(1.05, -0.5, 0.0),
	])))
	mesh.surface_set_material(1, right)
	return mesh


static func single_surface_triangle_proxy(material: Material = null) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _triangle_arrays(PackedVector3Array([
		Vector3(-1.0, -1.0, 0.0), Vector3(-1.0, 1.0, 0.0), Vector3(1.0, -1.0, 0.0),
	])))
	if material != null:
		mesh.surface_set_material(0, material)
	return mesh


static func zero_extent_proxy() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _triangle_arrays(PackedVector3Array([
		Vector3(0.25, 0.25, 0.25), Vector3(0.25, 0.25, 0.25), Vector3(0.25, 0.25, 0.25),
	])))
	return mesh


static func low_poly_sphere(radius: float = 1.4, height: float = 2.8,
		embedded_material: Material = null, radial_segments: int = 8, rings: int = 4) -> SphereMesh:
	var mesh := SphereMesh.new()
	mesh.radius = radius
	mesh.height = height
	mesh.radial_segments = radial_segments
	mesh.rings = rings
	if embedded_material != null:
		mesh.material = embedded_material
	return mesh


static func planar_quad(size: Vector2, material: Material = null) -> QuadMesh:
	var mesh := QuadMesh.new()
	mesh.size = size
	if material != null:
		mesh.material = material
	return mesh


## Authored proxy dictionaries used by the rendered benchmark.
## single  : Wanderer.tscn root MeshInstance3D (one sphere surface).
## multi   : OverriddenSphere (one sphere surface) + Group/EmbeddedSurfaces
##           (two-surface quad); HiddenMesh is intentionally not mapped.
static func benchmark_proxy_map(archetype_kind: String) -> Dictionary:
	if archetype_kind == "single":
		return {
			NodePath("."): low_poly_sphere(1.4, 2.8, FarCases.unshaded_material(Color(1.0, 0.0, 1.0))),
		}
	if archetype_kind == "multi":
		return {
			NodePath("OverriddenSphere"): low_poly_sphere(0.6, 1.2,
				FarCases.unshaded_material(Color(1.0, 0.0, 1.0))),
			NodePath("Group/EmbeddedSurfaces"): two_surface_triangle_proxy(
				FarCases.unshaded_material(Color(0.1, 0.9, 0.2)),
				FarCases.unshaded_material(Color(0.9, 0.2, 0.9))),
		}
	return {}


## Two-surface nested source scene with a two-surface triangle proxy.
static func nested_proxy_map() -> Dictionary:
	return {
		NodePath("OffsetGroup/Surfaces"): two_surface_triangle_proxy(
			FarCases.unshaded_material(Color(0.1, 0.9, 0.2)),
			FarCases.unshaded_material(Color(0.9, 0.2, 0.9))),
	}


## Source scene whose single visible mesh has no active material at all.
static func make_null_material_scene() -> PackedScene:
	var root := Node3D.new()
	root.name = "NullRoot"
	var quad := QuadMesh.new()
	quad.size = Vector2(1.5, 1.2)
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = "NoMaterialMesh"
	mesh_instance.mesh = quad
	root.add_child(mesh_instance)
	return FarCases.pack_scene(root)


## Single-surface proxy with an embedded red material, used against
## make_null_material_scene() to prove the source's null material wins.
static func null_material_proxy() -> ArrayMesh:
	return single_surface_triangle_proxy(FarCases.unshaded_material(Color(1.0, 0.0, 0.0)))


## Source scene with material_overlay, for preserving overlay behavior on
## proxied far layers.
static func make_overlay_scene() -> PackedScene:
	var root := Node3D.new()
	root.name = "OverlayRoot"
	var quad := QuadMesh.new()
	quad.size = Vector2(1.4, 1.0)
	quad.material = FarCases.unshaded_material(Color(0.2, 0.4, 0.9))
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = "OverlayMesh"
	mesh_instance.mesh = quad
	mesh_instance.position = Vector3(0.0, 2.0, 0.0)
	mesh_instance.material_overlay = FarCases.unshaded_material(Color(0.9, 0.9, 0.1))
	root.add_child(mesh_instance)
	return FarCases.pack_scene(root)


static func overlay_proxy_map() -> Dictionary:
	return {
		NodePath("OverlayMesh"): planar_quad(Vector2(0.8, 0.6), FarCases.unshaded_material(Color(0.1, 0.8, 0.8))),
	}


## Root is itself a MeshInstance3D, so its far proxy is keyed by NodePath(".").
static func make_root_mesh_scene() -> PackedScene:
	var root := MeshInstance3D.new()
	root.name = "RootMesh"
	var quad := QuadMesh.new()
	quad.size = Vector2(1.6, 1.0)
	quad.material = FarCases.unshaded_material(Color(0.95, 0.55, 0.15))
	root.mesh = quad
	return FarCases.pack_scene(root)


static func root_proxy_map() -> Dictionary:
	return {
		NodePath("."): planar_quad(Vector2(1.0, 0.6), FarCases.unshaded_material(Color(0.9, 0.2, 0.9))),
	}


static func visible_proxy_paths(scene: PackedScene) -> Array:
	var fresh := scene.instantiate()
	var result: Array = []
	var visible: Array = FarCases.visible_mesh_instances(fresh)
	for node in visible:
		result.append(fresh.get_path_to(node))
	fresh.free()
	return result


static func make_bounds_proxy_map() -> Dictionary:
	# Smaller zero-thickness planar proxy: its transformed bounds differ from
	# the source QuadMesh's bounds, proving bounds come from actual proxy geometry.
	return {
		NodePath("HugeOffset"): planar_quad(Vector2(1.0, 0.6), FarCases.unshaded_material(Color(0.9, 0.2, 0.9))),
	}
