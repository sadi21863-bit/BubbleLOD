extends SceneTree
## Fresh-install probe: proves the published addon zip registers BubbleLODManager
## in a brand-new project that has never built the extension.
##
## Extract the release zip into an empty project, copy this file next to
## `project.godot`, and run:
##
##   godot --path <project> --headless --script res://probe.gd
##
## Exit code 0 means the library loaded from `addons/bubble_lod/` and answered
## a script call. The install-test workflow runs exactly this on Linux and
## Windows; see docs/publishing.md.

func _initialize() -> void:
	if not ClassDB.class_exists("BubbleLODManager"):
		printerr("[install-test] FAIL: BubbleLODManager is not registered")
		quit(1)
		return

	var manager = ClassDB.instantiate("BubbleLODManager")
	if manager == null:
		printerr("[install-test] FAIL: BubbleLODManager exists but cannot be instantiated")
		quit(1)
		return

	root.add_child(manager)
	var stats = manager.call("debug_stats")
	if typeof(stats) != TYPE_DICTIONARY:
		printerr("[install-test] FAIL: debug_stats() did not return a Dictionary")
		quit(1)
		return

	print("[install-test] PASS: BubbleLODManager registered; debug_stats() returned %d keys" % stats.size())
	quit(0)
