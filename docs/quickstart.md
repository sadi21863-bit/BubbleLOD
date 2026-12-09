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
- For the far-visual band, the archetype scene should contain a `MeshInstance3D`; the band uses the first one it finds, including its mesh and material. Without one, entities are still pooled and simulated, but the far band is not drawn for that archetype.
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
- The optional far-visual band mirrors frozen entities up to `far_visual_radius` (default 450 m) into one MultiMesh per archetype.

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

## 5. Next steps

- [API reference](api.md) — every property, method and signal.
- [Architecture](architecture.md) — tier model, pooling, save format and known limitations.
- [Install](install.md) — upgrades and troubleshooting.
- The `demo/` project in the repository is a complete example, including a debug overlay and a 10k-entity crowd driver.
