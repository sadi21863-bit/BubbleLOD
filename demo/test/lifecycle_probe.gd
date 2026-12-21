extends Node3D
## Test archetype for the pooled-node lifecycle protocol (T20-T22).
##
## Implements the three optional hooks BubbleLOD detects by method name:
##   _bubble_lod_capture_state(handle: int) -> Variant
##   _bubble_lod_reset_state() -> void
##   _bubble_lod_restore_state(payload: Variant, handle: int) -> void
##
## The test script models game-owned state (health, inventory, animation and
## physics fields) that must never leak from one pooled-node owner to the
## next. Real archetypes replace these fields with their own state and reset
## animation players, timers, physics bodies, particles, child transforms,
## and other child state inside `_bubble_lod_reset_state()`.

var health: int = 100
var inventory: Dictionary = {}
var animation_state: String = ""
var animation_position: float = 0.0
var physics_velocity: Vector3 = Vector3.ZERO

# Test observability counters; intentionally not reset by the reset hook.
var capture_calls: int = 0
var reset_calls: int = 0
var restore_calls: int = 0
var last_capture_handle: int = 0
var last_restore_handle: int = 0
var last_restored_payload: Variant = null

# Optional re-entrancy probe: when enabled, the reset hook tries to call
# manager.spawn(). The manager must refuse mutating APIs while a state hook is
# running; reentrant_spawn_result records the refusal (0 = rejected).
var manager: BubbleLODManager = null
var reentrant_enabled: bool = false
var reentrant_spawn_result: int = -1

# Optional invalid-capture probe: when enabled, the capture hook returns an
# Object instead of a data-only value. The manager must reject it and clear
# the stored payload for that entity.
var capture_returns_object: bool = false

# Optional visibility probe: when enabled, the reset hook re-shows the
# manager's far-visual layers while clear_world()/load_world() is running.
# The manager's runtime reset must reconcile real layer visibility and hide
# them again rather than trusting a cached "hidden" flag.
var reveal_far_visuals_on_reset: bool = false


func _bubble_lod_capture_state(handle: int) -> Variant:
	capture_calls += 1
	last_capture_handle = handle
	if capture_returns_object:
		return RefCounted.new()
	return {
		"health": health,
		"inventory": inventory.duplicate(true),
		"animation_state": animation_state,
		"animation_position": animation_position,
		"physics_velocity": physics_velocity,
		"pitch": rotation.x,
		"roll": rotation.z,
		"scale": scale,
	}


func _bubble_lod_reset_state() -> void:
	reset_calls += 1
	if reentrant_enabled and manager != null:
		reentrant_enabled = false
		reentrant_spawn_result = int(manager.spawn(&"probe", Vector3.ZERO, 0.0))
	if reveal_far_visuals_on_reset:
		var parent := get_parent()
		if parent != null:
			for child in parent.get_children():
				if child is MultiMeshInstance3D and String(child.name).begins_with("FarVisual_"):
					child.visible = true
	health = 100
	inventory = {}
	animation_state = ""
	animation_position = 0.0
	physics_velocity = Vector3.ZERO
	# Transform, visibility and process mode are reset by BubbleLOD itself.
	# Game-owned child state (animation players, timers, physics bodies,
	# particles, child transforms, ...) belongs here so the next entity using
	# this pooled node starts clean.


func _bubble_lod_restore_state(payload: Variant, handle: int) -> void:
	restore_calls += 1
	last_restore_handle = handle
	last_restored_payload = payload
	if not (payload is Dictionary):
		return
	var state: Dictionary = payload
	health = int(state.get("health", 100))
	var saved_inventory: Dictionary = state.get("inventory", {})
	inventory = saved_inventory.duplicate(true)
	animation_state = String(state.get("animation_state", ""))
	animation_position = float(state.get("animation_position", 0.0))
	var saved_velocity: Vector3 = state.get("physics_velocity", Vector3.ZERO)
	physics_velocity = saved_velocity
	# Re-apply game-owned transform channels. Slot position and yaw stay
	# under BubbleLOD's control.
	var euler := rotation
	euler.x = float(state.get("pitch", 0.0))
	euler.z = float(state.get("roll", 0.0))
	rotation = euler
	var saved_scale: Vector3 = state.get("scale", Vector3.ONE)
	scale = saved_scale
