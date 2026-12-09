extends SceneTree
## Windowed screenshot helper for the Asset Store listing.
##
##   godot --path demo --resolution 1600x900 --script res://test/capture.gd
##
## Headless mode renders nothing, so this needs a real window. It boots
## main.tscn, lets the crowd settle, and writes demo/screenshots/demo-01.png.

const OUTPUT_DIR := "res://screenshots"
const WAIT_FRAMES := 150
const ENTITY_OVERRIDE := 30000


func _initialize() -> void:
	var scene: Node = load("res://main.tscn").instantiate()
	# The listing shot uses a denser field and a pulled-back camera than the
	# playable demo defaults.
	scene.set("total_entities", ENTITY_OVERRIDE)
	var camera := scene.get_node("Player/Camera3D") as Camera3D
	camera.position = Vector3(0, 360, 660)
	camera.rotation_degrees = Vector3(-28.6, 0, 0)
	root.add_child(scene)
	process_frame.connect(_capture, CONNECT_ONE_SHOT)


func _capture() -> void:
	for _i in WAIT_FRAMES:
		await process_frame

	var camera := root.get_camera_3d()
	if camera == null:
		printerr("[capture] no active 3D camera")
	else:
		print("[capture] camera at ", camera.global_position, " forward ", -camera.global_transform.basis.z)

	var manager := root.get_node_or_null("Root/SimManager")
	if manager != null:
		print("[capture] stats ", manager.debug_stats())
		var shown := 0
		for child in manager.get_children():
			if child is Node3D and child.visible and child.name != "PoolRoot":
				if shown < 5:
					print("[capture] node ", child.global_position)
				shown += 1
		print("[capture] visible Node3D children: ", shown)

	var image := root.get_texture().get_image()
	var directory := ProjectSettings.globalize_path(OUTPUT_DIR)
	DirAccess.make_dir_recursive_absolute(directory)
	var path := directory.path_join("demo-01.png")
	var error := image.save_png(path)
	if error != OK:
		printerr("[capture] save_png failed: ", error)
		quit(1)
		return
	print("[capture] wrote %s (%dx%d)" % [path, image.get_width(), image.get_height()])
	quit(0)
