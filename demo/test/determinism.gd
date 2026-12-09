extends SceneTree
## C++-vs-Rust determinism check for the frozen integration path.
##
## Run the same command against a `simulation_profile=cpp` build and a
## `simulation_profile=hybrid` build; the printed hash must match.
##
##   godot --path demo --headless --script res://test/determinism.gd
##
## It spawns a fixed set of entities, advances 10,000 forced ticks with no
## focus (so only frozen integration runs), and hashes the final positions and
## velocities in spawn order.

const ENTITY_COUNT := 1000
const TICK_COUNT := 10000


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


# FNV-1a 64, matching SimState::fnv1a().
func _fnv1a(data: PackedByteArray) -> int:
	var hash: int = -3750763034362895579
	for byte in data:
		hash = (hash ^ byte) * 1099511628211
	return hash


func _append_vec(bytes: PackedByteArray, value: Vector3) -> void:
	for component in [value.x, value.y, value.z]:
		var chunk := PackedByteArray()
		chunk.resize(4)
		chunk.encode_float(0, component)
		bytes.append_array(chunk)


func _run() -> void:
	var mgr := BubbleLODManager.new()
	root.add_child(mgr)
	mgr.activate_radius = 150.0
	mgr.deactivate_radius = 180.0
	mgr.far_visual_radius = 0.0
	mgr.register_archetype("w", load("res://Wanderer.tscn") as PackedScene, 1)

	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5EED
	var handles: Array[int] = []
	for i in ENTITY_COUNT:
		var handle := int(
			mgr.spawn(
				"w",
				Vector3(
					rng.randf_range(-100.0, 100.0),
					rng.randf_range(-100.0, 100.0),
					rng.randf_range(-100.0, 100.0)
				),
				rng.randf() * TAU
			)
		)
		if handle == 0:
			printerr("[determinism] spawn failed at entity ", i)
			quit(1)
			return
		handles.append(handle)
		mgr.set_entity_velocity(
			handle,
			Vector3(
				rng.randf_range(-8.0, 8.0),
				rng.randf_range(-8.0, 8.0),
				rng.randf_range(-8.0, 8.0)
			)
		)

	for _tick in TICK_COUNT:
		mgr.debug_force_tick(1.0 / 30.0)

	var bytes := PackedByteArray()
	for handle in handles:
		var state := mgr.get_state(handle)
		_append_vec(bytes, state["position"])
		_append_vec(bytes, state["velocity"])

	print("[determinism] entities=%d ticks=%d hash=%d" % [ENTITY_COUNT, TICK_COUNT, _fnv1a(bytes)])
	mgr.free()
	quit(0)
