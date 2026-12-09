# API reference — `BubbleLODManager`

GDScript-facing reference generated from `src/bubble_lod_manager.h` / `src/bubble_lod_manager.cpp`. The class extends `Node` and is registered at scene initialization level as `BubbleLODManager`.

```gdscript
var sim := BubbleLODManager.new()
add_child(sim)
```

All work happens on the main thread, normally inside `_physics_process` (or explicitly via `debug_force_tick()`). The manager needs a focus point (a valid `player_path` node or `debug_set_focus()`) before any activation or deactivation can occur; frozen-tier kinematics still advance without one.

## Exported properties

| Property | Type | Default | Meaning |
| --- | --- | --- | --- |
| `activate_radius` | `float` | `150.0` | Distance threshold (compared as squared distance) at which a frozen/unsynced entity becomes active. Negative values clamp to `0`. Raising it above `deactivate_radius` also raises `deactivate_radius` to match. |
| `deactivate_radius` | `float` | `180.0` | Exit threshold; an active entity freezes only when its squared distance is **greater** than this. Values below `activate_radius` clamp up to `activate_radius`. |
| `sim_tick_hz` | `float` | `30.0` | Frozen-tier tick rate. Values below `1.0` clamp to `1.0`. |
| `spawn_budget_per_frame` | `int` | `24` | Maximum activations per simulation tick. Values below `0` clamp to `0`. Despite the name, the budget is applied per tick; `_physics_process` may run up to 4 ticks in one frame. |
| `player_path` | `NodePath` | empty | Path resolved with `get_node_or_null()` relative to the manager. Must resolve to a `Node3D`; the focus is its `global_position`. |
| `pool_allow_grow` | `bool` | `true` | When `false`, an empty archetype pool makes activation fail and emits `pool_exhausted` instead of instantiating a new node. |
| `pool_max_size` | `int` | `0` | Hard cap on live pooled nodes across all archetypes. `0` disables the cap. The cap is checked only when a pool is empty and `pool_allow_grow` is `true`; prewarmed pools may already exceed it. |
| `simulate_when_paused` | `bool` | `false` | When `false`, `_physics_process()` skips simulation while the SceneTree is paused or `Engine.time_scale == 0`. `debug_force_tick()` always runs. |
| `far_visual_radius` | `float` | `450.0` | Optional T1 band: frozen entities with `activate_radius < dist <= far_visual_radius` are streamed into one `MultiMeshInstance3D` per archetype. `0` (or a value at/below `activate_radius`) disables it. |

Hysteresis is the pair `activate_radius` / `deactivate_radius`: an entity already active stays active anywhere inside `deactivate_radius`, so strafing the 150–180 m ring produces no churn.

## Methods

### `register_archetype(name: StringName, scene: PackedScene, pool_size: int) -> void`

Registers (or re-registers) an archetype and pre-instantiates `pool_size` nodes into its pool. Negative `pool_size` is treated as `0`. The scene root must be a `Node3D`; a null scene, an empty name, or a non-`Node3D` root logs an error and is rejected. Re-registering an existing name reuses the same archetype id, replaces the stored scene, and **appends** another `pool_size` instances to the existing pool rather than clearing it.

### `spawn(archetype: StringName, position: Vector3, rotation_y: float) -> int`

Allocates a slot and returns its packed handle. The entity always starts in `"frozen"` state, at `position`, with yaw `rotation_y` (radians) and **zero velocity**. `spawn()` never takes a node from the pool. An unregistered archetype logs an error and returns `0`; `0` is never a valid handle.

### `despawn(handle: int) -> bool`

Removes the entity and recycles its slot. If the entity was active, its node is disconnected from the watchdog and returned to the archetype pool. Returns `false` for a stale, unknown, or already-despawned handle. Does **not** emit `entity_deactivated`.

### `get_state(handle: int) -> Dictionary`

Returns a snapshot, or an empty `Dictionary` for an invalid/stale handle. Keys:

| Key | Type | Value |
| --- | --- | --- |
| `position` | `Vector3` | Last known simulation position (written back from the node on deactivation). |
| `velocity` | `Vector3` | Current velocity plane value (zero until `set_entity_velocity()` is called). |
| `health` | `int` | Always `100` in the current scaffold. |
| `archetype` | `StringName` | Registered archetype name. |
| `state` | `String` | `"frozen"`, `"active"`, or `"unsynced"`. |
| `index` | `int` | Slot index (lower 32 bits of the handle). |
| `generation` | `int` | Slot generation, 31-bit masked. |
| `handle` | `int` | The handle argument, echoed back. |

### `set_entity_velocity(handle: int, velocity: Vector3) -> bool`

Sets the velocity plane for a live entity. Frozen entities integrate it on every simulation tick (`position += velocity * tick_delta`). While an entity is `active`, its node transform is authoritative, so the velocity is stored but not integrated until the entity freezes again. Returns `false` for a stale or unknown handle.

### `query_radius(center: Vector3, radius: float) -> Array`

Returns an `Array` of integer handles for every live slot (frozen, active, or unsynced) whose position is within `radius` of `center`, inclusive. Negative radii return an empty array. Linear scan over capacity.

### `debug_stats() -> Dictionary`

| Key | Type | Meaning |
| --- | --- | --- |
| `active` | `int` | Slots in `"active"` state. |
| `frozen` | `int` | Slots in `"frozen"` state. |
| `unsynced` | `int` | Slots in `"unsynced"` state. |
| `far_visual` | `int` | Frozen entities currently streamed into the per-archetype far-visual MultiMeshes. |
| `total` | `int` | Live slots (`active + frozen + unsynced`). |
| `activations_last_tick` | `int` | Activations performed by the most recent tick. |
| `deactivations_last_tick` | `int` | Deactivations performed by the most recent tick. |
| `sim_ms_last_tick` | `float` | Wall-clock duration of the most recent tick, in milliseconds. |
| `pool_free` | `Dictionary` | Parked node count per archetype name: `{ &"wanderer": 256, ... }`. |

Counters are reset at the start of every tick, including ticks driven by `debug_force_tick()`.

### `debug_set_focus(position: Vector3) -> void`

Sets a manual focus point and marks it valid. A resolvable `player_path` takes priority over this value; the manual focus is used as a fallback.

### `debug_force_tick(delta: float) -> void`

Runs one full simulation tick immediately with the given `delta`, bypassing the accumulator and the 4-tick cap. It does **not** call `pull_active_positions()` first, so active-node transforms are not sampled before the tick. Intended for tests and tooling.

### `save_world(path: String) -> Error`

Writes a versioned binary snapshot of the whole world: archetypes, slot metadata, position/velocity planes, and the free list. The snapshot is written to a sibling `.tmp` file, flushed, closed, and renamed over the target, so a crash or full disk leaves the previous save intact. Active-node transforms are written back first, but nodes themselves are not serialized: ACTIVE slots become FROZEN in the file, so a successful `load_world()` always resumes with zero active nodes. Returns `OK`, `ERR_INVALID_PARAMETER` for an empty path, or a `FileAccess`/rename error (`ERR_FILE_CANT_OPEN`, `ERR_FILE_CANT_WRITE`) on failure.

### `load_world(path: String) -> Error`

Reads and validates a snapshot produced by `save_world()`. The registered archetype set must match the snapshot exactly (same names; order and internal ids are remapped). Returns `OK`, `ERR_FILE_CANT_OPEN`/`ERR_FILE_CANT_READ` for I/O failures, `ERR_FILE_UNRECOGNIZED` for a bad magic or unsupported version, `ERR_FILE_CORRUPT` for a bad checksum/size or inconsistent slot metadata, and `ERR_INVALID_DATA` for an archetype mismatch. On any error the running world is left untouched. Existing active nodes are parked into their pools before the loaded state is committed.

## Signals

| Signal | Arguments | When |
| --- | --- | --- |
| `entity_activated` | `index: int, generation: int, node: Node3D` | After a node is reparented, positioned, made visible, and marked active. Emitted from inside the tick. |
| `entity_deactivated` | `index: int, generation: int` | After the node's position/yaw are written back, the node is parked, and the slot is marked frozen. Emitted from inside the tick. |
| `pool_exhausted` | `archetype: StringName` | Activation could not obtain a node because `pool_allow_grow` is `false`, `pool_max_size` is reached, or instantiation failed. Emitted at most once per archetype per tick. |
| `focus_lost` | none | A previously resolvable `player_path` node disappeared. All active entities are frozen (with `entity_deactivated`) before the signal is emitted. Emitted once per loss, not on startup with a bad path. |

`index` and `generation` are the two halves of a handle: `handle == (generation << 32) | index`. Signals are not emitted for `despawn()`, and the watchdog path deliberately does not emit `entity_deactivated`.

## Handles

Handles are packed signed 64-bit integers:

```text
handle = (generation << 32) | index
```

- `index` is the slot, reused through a free list.
- `generation` starts at `1`, increments on despawn, and is masked to 31 bits (`0x7FFFFFFF`); zero is skipped, so the packed value always stays positive and fits a GDScript `int`.
- `despawn()` and `get_state()` validate both index and generation. A stale handle is rejected (`false` / empty `Dictionary`) instead of aliasing a recycled entity.

## Usage example

```gdscript
extends Node3D

@onready var sim: BubbleLODManager = $SimManager

func _ready() -> void:
    sim.activate_radius = 150.0
    sim.deactivate_radius = 180.0
    sim.sim_tick_hz = 30.0
    sim.spawn_budget_per_frame = 24
    sim.player_path = ^"../Player"

    sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256)

    sim.entity_activated.connect(_on_entity_activated)
    sim.entity_deactivated.connect(_on_entity_deactivated)
    sim.pool_exhausted.connect(_on_pool_exhausted)

    for i in 10_000:
        var pos := Vector3(randf_range(-1000.0, 1000.0), 0.0, randf_range(-1000.0, 1000.0))
        sim.spawn("wanderer", pos, randf() * TAU)


func _on_entity_activated(index: int, generation: int, node: Node3D) -> void:
    # Bind gameplay logic here. `node` is a pooled archetype instance.
    pass


func _on_entity_deactivated(index: int, generation: int) -> void:
    pass


func _on_pool_exhausted(archetype: StringName) -> void:
    push_warning("bubble_lod: pool exhausted for %s" % archetype)
```

## Behavior notes

- **Frozen motion.** `set_entity_velocity()` writes the velocity plane; the fixed tick integrates it for frozen/unsynced entities. Active nodes remain authoritative and may move freely; their velocity is only used again after deactivation.
- **Active nodes are authoritative.** Each physics frame `_physics_process()` pulls `global_position` from every active node into the SoA position plane. The manager never writes active transforms per frame; gameplay scripts may move the node freely.
- **Deactivation write-back** captures `global_position` and global yaw only. Other node properties are not sampled.
- **Activation requires a tick.** Spawning inside the activate radius does not create a node immediately; the next tick (or `debug_force_tick()`) performs the transition.
- **Save/load never restores nodes.** A loaded entity is frozen or unsynced; it takes a pooled node on the next tick if it is inside the bubble.
- **Pause policy.** `simulate_when_paused = false` (default) skips `_physics_process()` while paused or at `time_scale == 0`; `debug_force_tick()` ignores both.
- **Focus loss.** If `player_path` resolved on an earlier tick and the node is later freed/removed, the next tick parks every active node, freezes those entities, emits `entity_deactivated` per entity, then emits `focus_lost`. A path that was never valid only skips transitions.
- **Far-visual band.** For each archetype, the manager extracts the first `MeshInstance3D` from the archetype scene and creates one `MultiMeshInstance3D`. Frozen entities between `activate_radius` and `far_visual_radius` are written into it each tick via a single `set_buffer()` upload. The band is visual only: those entities still have no nodes or gameplay logic.
