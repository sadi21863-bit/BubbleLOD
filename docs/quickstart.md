# Quick start

This page is the longer walkthrough behind the README's five-step quick start. It assumes the addon is installed; see [install.md](install.md) if it is not.

## 1. Create the manager

Add a `BubbleLODManager` node next to your player. Point `player_path` at the player node so the bubble follows it, and register one archetype per entity type:

```gdscript
extends Node3D

@onready var sim: BubbleLODManager = $SimManager

func _ready() -> void:
    sim.player_path = ^"../Player"
    sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256)
```

- The third argument is the pool size for that archetype.
- For the far-visual band, every visible static `MeshInstance3D` in the archetype scene gets one far layer using its accumulated relative transform and surface materials; hidden meshes are skipped. Skinned/animated deformation, blend shapes and non-mesh visuals are not represented. Without any visible static mesh, entities are still pooled and simulated, but the far band is not drawn for that archetype.
- Register every archetype before spawning entities of that type.

## 2. Spawn entities

```gdscript
func _ready() -> void:
    # ... after register_archetype ...

    for i in 10_000:
        var pos := Vector3(randf_range(-1000, 1000), 0, randf_range(-1000, 1000))
        var handle := sim.spawn("wanderer", pos, randf() * TAU)
        sim.set_entity_velocity(handle, Vector3(randf_range(-2, 2), 0, randf_range(-2, 2)))
```

`spawn()` returns a handle; keep it if you need `despawn()` or `get_state()` later. The yaw argument is required (radians); pass `0.0` if the entity does not need a facing.

## 3. Run it

Run the scene. The manager ticks itself in `_physics_process()`:

- Entities inside `activate_radius` (default 150 m) get a pooled node and become active.
- Entities outside stay in flat arrays and integrate their velocity at `sim_tick_hz` (default 30 Hz).
- The optional far-visual band mirrors frozen entities up to `far_visual_radius` (default 450 m) into one MultiMesh per visible static `MeshInstance3D` in the archetype scene.

Move the player and watch `debug_stats()` or the demo overlay: `active` should track the number of entities inside the radius, while `frozen` grows with the population.

## 4. Tune

| Need | Property |
| --- | --- |
| Bigger or smaller active area | `activate_radius` / `deactivate_radius` |
| Cheaper or smoother frozen motion | `sim_tick_hz` |
| Fewer activations per tick | `spawn_budget_per_frame` |
| Bound memory | `pool_max_size` (connect `pool_exhausted` to see when it bites) |
| Hide distant entities entirely | `far_visual_radius = 0` |
| Keep simulating while paused | `simulate_when_paused` |

## 5. Keep state across pool reuse and saves

Pooled nodes are reused. BubbleLOD resets the root transform (to the archetype
baseline plus slot position/yaw), visibility and process mode before each
activation, but it cannot know your script fields, child nodes, animation
players or physics state. Add the optional lifecycle hooks to the archetype
root script:

```gdscript
extends Node3D

var heat := 0.0

func _bubble_lod_capture_state(_handle: int) -> Variant:
    return {"heat": heat}

func _bubble_lod_reset_state() -> void:
    heat = 0.0
    $AnimationPlayer.stop()

func _bubble_lod_restore_state(payload: Variant, _handle: int) -> void:
    if payload is Dictionary:
        heat = float(payload.get("heat", 0.0))
```

- `_bubble_lod_capture_state(handle)` runs when the entity leaves the bubble
  and during `save_world()`; return a data-only payload, or `null` for none.
- `_bubble_lod_reset_state()` runs every time a node returns to the pool
  (including `despawn()`); reset all game-owned state to fresh-scene defaults.
- `_bubble_lod_restore_state(payload, handle)` runs on activation, after the
  node is positioned, before `entity_activated`.
- Per-entity pitch/roll/scale and any other state not owned by BubbleLOD must
  be captured and restored in the hooks.
- Payloads must be data-only (no Objects, Callables, Signals, RIDs or cyclic
  containers), and the whole snapshot must fit the 512 MiB load limit.
  `set_entity_payload(handle, payload)` / `get_entity_payload(handle)` store
  and read payloads directly; `null` clears.
- Hooks must not call mutating manager methods re-entrantly.
- An archetype's scene is fixed once registered: re-registering the same
  `PackedScene` resource is a no-op; use a new archetype name for a different
  scene.
- Save format is version 2; version 1 snapshots remain readable with no
  payloads.

See [State hooks and payloads](api.md#state-hooks-and-payloads) for the full
contract.

## 6. Next steps

- [API reference](api.md) — every property, method and signal.
- [Architecture](architecture.md) — tier model, pooling, save format and known limitations.
- [Install](install.md) — upgrades and troubleshooting.
- The `demo/` project in the repository is a complete example, including a debug overlay and a 10k-entity crowd driver.
