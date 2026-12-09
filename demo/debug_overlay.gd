extends Node3D
## Debug visualizer for the bubble_lod demo.
##
## Draws the activation and deactivation radii as rings around the player and
## a small HUD with the current tier counts. Purely a demo aid: the manager and
## the extension do not depend on it.

@export var manager_path: NodePath = ^"../SimManager"
@export var player_path: NodePath = ^"../Player"
@export var activate_color: Color = Color(0.2, 1.0, 0.4, 0.65)
@export var deactivate_color: Color = Color(1.0, 0.55, 0.1, 0.65)
@export var ring_segments: int = 128
@export var hud_update_seconds: float = 0.25

var _manager: BubbleLODManager = null
var _player: Node3D = null
var _activate_ring: MeshInstance3D = null
var _deactivate_ring: MeshInstance3D = null
var _label: Label = null
var _elapsed: float = 0.0


func _ready() -> void:
	_manager = get_node_or_null(manager_path) as BubbleLODManager
	_player = get_node_or_null(player_path) as Node3D
	_activate_ring = _make_ring(activate_color)
	_deactivate_ring = _make_ring(deactivate_color)

	var layer := CanvasLayer.new()
	add_child(layer)
	_label = Label.new()
	_label.position = Vector2(16, 12)
	_label.add_theme_font_size_override("font_size", 22)
	_label.add_theme_color_override("font_color", Color.WHITE)
	_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	_label.add_theme_constant_override("shadow_offset_x", 2)
	_label.add_theme_constant_override("shadow_offset_y", 2)
	layer.add_child(_label)

	_refresh()


func _make_ring(color: Color) -> MeshInstance3D:
	var mesh := TorusMesh.new()
	mesh.inner_radius = 0.985
	mesh.outer_radius = 1.0
	# `rings` is the number of segments around the torus (the circle we see);
	# `ring_segments` is the tube cross-section. Keep the circle smooth.
	mesh.rings = ring_segments
	mesh.ring_segments = 6

	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.albedo_color = color

	var ring := MeshInstance3D.new()
	ring.mesh = mesh
	ring.material_override = material
	add_child(ring)
	return ring


func _process(delta: float) -> void:
	if _manager == null or _player == null:
		return

	global_position = _player.global_position
	_refresh()

	_elapsed += delta
	if _elapsed < hud_update_seconds:
		return
	_elapsed = 0.0
	var stats: Dictionary = _manager.debug_stats()
	_label.text = "active=%d  frozen=%d  churn=%d/%d  sim_ms=%.3f" % [
		int(stats.get("active", 0)),
		int(stats.get("frozen", 0)),
		int(stats.get("activations_last_tick", 0)),
		int(stats.get("deactivations_last_tick", 0)),
		float(stats.get("sim_ms_last_tick", 0.0)),
	]


func _refresh() -> void:
	if _manager == null or _player == null:
		return
	var activate_radius: float = _manager.activate_radius
	var deactivate_radius: float = _manager.deactivate_radius
	_activate_ring.scale = Vector3(activate_radius, 1.0, activate_radius)
	_deactivate_ring.scale = Vector3(deactivate_radius, 1.0, deactivate_radius)
