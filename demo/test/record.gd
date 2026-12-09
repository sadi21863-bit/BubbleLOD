extends SceneTree
## Records a short windowed clip of the demo as PNG frames, for the README GIF.
##
##   godot --path demo --resolution 1280x720 --script res://test/record.gd
##
## Headless mode renders nothing. Frames are written to
## demo/screenshots/frames/ and assembled into demo.gif by
## scripts/make_demo_gif.py.

const OUTPUT_DIR := "res://screenshots/frames"
const WARMUP_FRAMES := 90
const FRAMES := 72
const OUT_WIDTH := 640
const OUT_HEIGHT := 360


func _initialize() -> void:
	var scene: Node = load("res://main.tscn").instantiate()
	# Close enough that the rings and the active spheres read at GIF size.
	var camera := scene.get_node("Player/Camera3D") as Camera3D
	camera.position = Vector3(0, 150, 320)
	camera.rotation_degrees = Vector3(-22, 0, 0)
	root.add_child(scene)
	process_frame.connect(_record, CONNECT_ONE_SHOT)


func _record() -> void:
	for _i in WARMUP_FRAMES:
		await process_frame

	var directory := ProjectSettings.globalize_path(OUTPUT_DIR)
	DirAccess.make_dir_recursive_absolute(directory)

	for frame in FRAMES:
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		image.resize(OUT_WIDTH, OUT_HEIGHT, Image.INTERPOLATE_BILINEAR)
		var path := directory.path_join("frame_%03d.png" % frame)
		var error := image.save_png(path)
		if error != OK:
			printerr("[record] save_png failed at frame ", frame, ": ", error)
			quit(1)
			return

	print("[record] wrote %d frames to %s" % [FRAMES, directory])
	quit(0)
