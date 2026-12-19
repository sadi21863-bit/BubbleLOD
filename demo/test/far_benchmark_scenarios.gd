extends RefCounted
## Shared deterministic scenario definitions for the far-band profiling harness
## and the windowed rendered benchmark (Phase 2B-3).
##
## Existing Phase 2A/2B scenarios keep their exact radii/layout:
##   active_only, frozen_no_far, frozen_far, mixed
## Phase 2B-3 adds controlled movement/transition scenarios:
##   frozen_far_sparse    all far; 1% of far members move (stable membership)
##   frozen_far_moving    all far; every far member moves (stable membership)
##   mixed_sparse         mixed layout; 1% of far members move (stable membership)
##   mixed_moving         mixed layout; every far member moves (stable membership)
##   transitions          all-far layout; focus toggles every 15 ticks, forcing
##                        the full-rebuild fallback once per toggle interval
##
## Moving velocities are chosen deterministically so every moving far member
## stays inside its far band for the measurement horizon (the benchmark passes
## warmup + max-duration + margin). This isolates dirty-member incremental work
## from membership-crossing fallback ticks. Actual membership crossings and
## active/far transitions are covered by the headless T28 suite and windowed
## far_dirty_parity.gd verification.

const FIELD_HALF_EXTENT := 500.0
const FIELD_SEED := 0xB0BB1E
const SIM_TICK_HZ := 30.0

const SCENARIOS := [
	"active_only",
	"frozen_no_far",
	"frozen_far",
	"mixed",
	"frozen_far_sparse",
	"frozen_far_moving",
	"mixed_sparse",
	"mixed_moving",
	"transitions",
]

const TRANSITION_INTERVAL_TICKS := 15
const TRANSITION_FOCUS := Vector3(150.0, 0.0, 150.0)
const SPARSE_MODULUS := 100
const FROZEN_FAR_MOVING_SPEED := 2.0
const MIXED_MOVING_MAX_SPEED := 4.0
const MIXED_ACTIVATE_RADIUS := 150.0
const MIXED_FAR_RADIUS := 450.0
const FROZEN_FAR_RADIUS := 2000.0


static func radii(scenario: String) -> Dictionary:
	match scenario:
		"active_only":
			return {"activate": 2000.0, "deactivate": 2100.0, "far": 0.0}
		"frozen_no_far":
			return {"activate": 0.0, "deactivate": 0.0, "far": 0.0}
		"mixed", "mixed_sparse", "mixed_moving":
			return {"activate": MIXED_ACTIVATE_RADIUS, "deactivate": 180.0, "far": MIXED_FAR_RADIUS}
		_:
			return {"activate": 0.0, "deactivate": 0.0, "far": FROZEN_FAR_RADIUS}


static func motion_mode(scenario: String) -> String:
	match scenario:
		"frozen_far_sparse", "mixed_sparse":
			return "sparse_far_1_percent"
		"frozen_far_moving", "mixed_moving":
			return "all_far_moving"
		"transitions":
			return "scripted_focus_transitions"
		_:
			return "static"


static func is_moving_scenario(scenario: String) -> bool:
	return motion_mode(scenario) == "sparse_far_1_percent" \
			or motion_mode(scenario) == "all_far_moving"


static func is_transition_scenario(scenario: String) -> bool:
	return scenario == "transitions"


## Whether a spawned position starts inside the far band for the scenario.
## Positions are on the y=0 field around the origin focus.
static func is_far_candidate(scenario: String, distance_sq: float) -> bool:
	match scenario:
		"mixed", "mixed_sparse", "mixed_moving":
			return distance_sq > MIXED_ACTIVATE_RADIUS * MIXED_ACTIVATE_RADIUS \
					and distance_sq <= MIXED_FAR_RADIUS * MIXED_FAR_RADIUS
		"frozen_far", "frozen_far_sparse", "frozen_far_moving", "transitions":
			return distance_sq > 0.0 and distance_sq <= FROZEN_FAR_RADIUS * FROZEN_FAR_RADIUS
		_:
			return false


## Stable sparse selection by far-member ordinal in spawn order (1%).
static func should_move_far(scenario: String, far_ordinal: int) -> bool:
	match motion_mode(scenario):
		"all_far_moving":
			return true
		"sparse_far_1_percent":
			return far_ordinal % SPARSE_MODULUS == 0
		_:
			return false


## Deterministic per-entity velocity for a moving far member. The caller must
## assign it only for far candidates selected by should_move_far(). Directions
## are derived from the initial position; no RNG state is consumed so the spawn
## layout stays identical to the static scenarios.
static func velocity_for_far_entity(scenario: String, entity_index: int,
		position: Vector3, horizon_seconds: float) -> Vector3:
	var horizon: float = maxf(horizon_seconds, 0.1)
	var radius: float = sqrt(position.x * position.x + position.z * position.z)
	if scenario == "frozen_far_sparse" or scenario == "frozen_far_moving":
		# Move radially outward. Initial field points are within ~708 m of the
		# origin (inside the 2000 m far band), and the speed is horizon-scaled so
		# every point stays well inside the far band. Outward motion expands the
		# conservative layer AABB (exercising incremental AABB updates) while
		# preserving stable membership. A near-origin entity is impossible in the
		# deterministic field layout (spawn remaps exact origin), but use an
		# index-derived fallback direction defensively.
		var outward := Vector3(position.x, 0.0, position.z)
		if outward.length_squared() > 1e-12:
			outward = outward.normalized()
		else:
			var fallback_angle: float = fposmod(float(entity_index) * 2.399963229728653, TAU)
			outward = Vector3(cos(fallback_angle), 0.0, sin(fallback_angle))
		var outward_budget: float = maxf(1.0, FROZEN_FAR_RADIUS * 0.5 - radius)
		var speed: float = minf(FROZEN_FAR_MOVING_SPEED, outward_budget / horizon)
		return outward * speed
	if scenario == "mixed_sparse" or scenario == "mixed_moving":
		if radius <= 300.0:
			# Tangent path at r <= 300 m; scale speed by the horizon-safe margin
			# so radius at the horizon stays below the 450 m outer boundary.
			var tangent := Vector3(-position.z, 0.0, position.x)
			if tangent.length_squared() > 1e-12:
				tangent = tangent.normalized()
			else:
				tangent = Vector3.RIGHT
			var tangent_budget: float = 0.5 * sqrt(maxf(0.0, MIXED_FAR_RADIUS * MIXED_FAR_RADIUS - radius * radius))
			var tangent_speed: float = minf(MIXED_MOVING_MAX_SPEED, tangent_budget / horizon)
			return tangent * tangent_speed
		# Inward path for r > 300 m: keep 40% of the margin to the 150 m inner
		# boundary at the horizon, scaled for the horizon.
		var inward_budget: float = 0.4 * (radius - MIXED_ACTIVATE_RADIUS)
		var inward_speed: float = minf(MIXED_MOVING_MAX_SPEED, inward_budget / horizon)
		var radial_inward := Vector3(-position.x, 0.0, -position.z).normalized()
		return radial_inward * inward_speed
	return Vector3.ZERO


## Focus applied before a 0-based simulation tick. Tick 0 is the setup tick at
## the origin; transitions alternates origin and TRANSITION_FOCUS every
## TRANSITION_INTERVAL_TICKS ticks, forcing full far rebuilds on toggle ticks
## while counts remain constant (all entities stay inside the 2000 m band).
static func focus_for_tick(scenario: String, tick_index: int) -> Vector3:
	if is_transition_scenario(scenario) and tick_index > 0:
		if (tick_index / TRANSITION_INTERVAL_TICKS) % 2 == 1:
			return TRANSITION_FOCUS
	return Vector3.ZERO


static func metadata(scenario: String) -> Dictionary:
	return {
		"motion_mode": motion_mode(scenario),
		"sparse_modulus": SPARSE_MODULUS if motion_mode(scenario) == "sparse_far_1_percent" else 0,
		"transition_interval_ticks": TRANSITION_INTERVAL_TICKS if is_transition_scenario(scenario) else 0,
		"transition_focus": [TRANSITION_FOCUS.x, TRANSITION_FOCUS.y, TRANSITION_FOCUS.z],
		"frozen_far_moving_speed": FROZEN_FAR_MOVING_SPEED,
		"mixed_moving_max_speed": MIXED_MOVING_MAX_SPEED,
	}
