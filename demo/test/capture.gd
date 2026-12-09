extends SceneTree
## Windowed screenshot helper for the Asset Store listing.
##
##   godot --path demo --resolution 1280x720 --script res://test/capture.gd
##
## Headless mode renders nothing, so this needs a real window. It boots
## main.tscn with a denser field and a pulled-back camera, lets the crowd
## settle, and writes demo/screenshots/demo-01.png (1280x720, 16:9).
##
## Optional overrides (everything after `--`):
##
##   --out=demo-02.png --entities=30000 --height=140 --back=260 --pitch=-25
##
## `height`/`back` are offsets from the moving player, and `pitch` is the
## camera's downward tilt in degrees.

const OUTPUT_DIR := "res://screenshots"
const WAIT_FRAMES := 150

# Listing defaults: a dense field seen from high enough to show the whole
# active bubble plus the far-visual band.
const DEFAULT_ENTITIES := 30000
const DEFAULT_HEIGHT := 360.0
const DEFAULT_BACK := 660.0
const DEFAULT_PITCH := -28.6

var _out_name := "demo-01.png"
var _entities := DEFAULT_ENTITIES
var _height := DEFAULT_HEIGHT
var _back := DEFAULT_BACK
var _pitch := DEFAULT_PITCH


func _initialize() -> void:
	_parse_args()

	var scene: Node = load("res://main.tscn").instantiate()
	scene.set("total_entities", _entities)
	var camera := scene.get_node("Player/Camera3D") as Camera3D
	camera.position = Vector3(0, _height, _back)
	camera.rotation_degrees = Vector3(_pitch, 0, 0)

	root.add_child(scene)
	process_frame.connect(_capture, CONNECT_ONE_SHOT)


func _parse_args() -> void:
	for arg in OS.get_cmdline_user_args():
		var key := arg.get_slice("=", 0)
		var value := arg.get_slice("=", 1)
		match key:
			"--out":
				_out_name = value
			"--entities":
				_entities = int(value)
			"--height":
				_height = float(value)
			"--back":
				_back = float(value)
			"--pitch":
				_pitch = float(value)
			_:
				printerr("[capture] unknown argument: ", arg)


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

	var image := root.get_texture().get_image()
	var directory := ProjectSettings.globalize_path(OUTPUT_DIR)
	DirAccess.make_dir_recursive_absolute(directory)
	var path := directory.path_join(_out_name)
	var error := image.save_png(path)
	if error != OK:
		printerr("[capture] save_png failed: ", error)
		quit(1)
		return
	print("[capture] wrote %s (%dx%d)" % [path, image.get_width(), image.get_height()])
	quit(0)
