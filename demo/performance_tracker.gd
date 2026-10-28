extends Node3D
## Demo driver for the hybrid_sim extension.
## Spawns a large crowd of wanderers, orbits the focus node so the manager
## churns activations/deactivations as it sweeps, and periodically prints
## simulation stats (frames are counted from physics ticks).

@export var total_entities: int = 10000
@export var focus_orbit_radius: float = 400.0
@export var focus_orbit_seconds: float = 45.0
@export var print_enabled: bool = true

@onready var _manager: HybridSimulationManager = $SimManager
@onready var _player: Node3D = $Player

var _frame: int = 0


func _ready() -> void:
	_manager.register_archetype("wanderer", load("res://Wanderer.tscn") as PackedScene, 256)
	# Spawned wanderers carry zero velocity under the current scaffold contract,
	# so they stay exactly where spawned; the focus orbit still exercises
	# activation/deactivation churn as it sweeps the field. A set_entity_velocity
	# API is planned later - once available, give spawned entities non-zero
	# velocity here for real movement coverage.
	for _i in range(total_entities):
		_manager.spawn("wanderer", Vector3(randf_range(-1000.0, 1000.0), 0.0, randf_range(-1000.0, 1000.0)), randf() * TAU)


func _physics_process(_delta: float) -> void:
	_frame += 1
	var t := float(Time.get_ticks_msec()) / (1000.0 * focus_orbit_seconds) * TAU
	_player.global_position = Vector3(cos(t) * focus_orbit_radius, 0.0, sin(t) * focus_orbit_radius)
	# Every 60th physics frame, print a stats line; every 600th frame also
	# print the per-archetype pool free counts (600 % 60 == 0, so the nested
	# branch always fires with a fresh debug_stats() in scope).
	if print_enabled and _frame % 60 == 0:
		var s := _manager.debug_stats()
		print(
			"[perf] frame=%d active=%d frozen=%d churn=%d/%d sim_ms=%.3f total=%d" % [
				Engine.get_frames_drawn(),
				s["active"],
				s["frozen"],
				s["activations_last_tick"],
				s["deactivations_last_tick"],
				s["sim_ms_last_tick"],
				s["total"],
			]
		)
		if _frame % 600 == 0:
			print("[perf] pool_free=", s["pool_free"])
