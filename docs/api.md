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
| `far_visual_radius` | `float` | `450.0` | Optional T1 band: frozen entities with `activate_radius < dist <= far_visual_radius` are streamed into one `MultiMeshInstance3D` per visible static `MeshInstance3D` in the archetype scene (see [Far-visual band](#far-visual-band)). `0` (or a value at/below `activate_radius`) disables it. |

Hysteresis is the pair `activate_radius` / `deactivate_radius`: an entity already active stays active anywhere inside `deactivate_radius`, so strafing the 150–180 m ring produces no churn.

## Methods

### `register_archetype(name: StringName, scene: PackedScene, pool_size: int, far_proxies: Dictionary = {}) -> void`

Registers an archetype and pre-instantiates `pool_size` nodes into its pool. Negative `pool_size` is treated as `0`. The scene root must be a `Node3D`; a null scene, an empty name, or a non-`Node3D` root logs an error and registers nothing. Registration captures the archetype baseline from a fresh scene instance - root transform (including pitch/roll/scale and yaw), visibility, process mode, and far-visual layers (relative transforms, meshes/materials and mesh AABBs) - before the name is committed. When `pool_size` is `0`, the probe instance is freed after capturing the baseline.

`far_proxies` is optional (the three-argument call is unchanged and equivalent to `{}`). It maps **relative `NodePath` keys** (resolved against the instantiated archetype scene root; use `NodePath(".")` when the root itself is the visible source `MeshInstance3D`) to non-null authored `Mesh` resources used only by the far-visual band for that visible static source mesh. Missing entries fall back to the source mesh for that layer; active/restored nodes always use the original scene. Registration validates every entry before committing the archetype and rejects the call atomically (leaving the name unregistered or an existing archetype untouched) for non-`NodePath` keys, empty/absolute paths, `..` traversal, subnames, null/non-`Mesh` values, unresolved or hidden/non-mesh/ineligible targets, duplicate aliases resolving to the same source layer, zero or mismatched source/proxy surface counts, or invalid proxy AABBs (non-finite position/size, negative size, or all axes at or below `0.0001`; zero-thickness planar proxies are accepted). Source-resolved active materials are authoritative per surface, including `null` (proxy embedded materials are never allowed to fill a source-null slot), `material_overlay` is copied from the source `MeshInstance3D`, and far bounds are computed from the final rendered mesh AABB.

An archetype's scene and normalized proxy configuration are immutable once registered. Re-registering the **same `PackedScene` resource instance** with the same normalized proxy configuration (same resolved layer -> proxy resource mapping, regardless of dictionary order or equivalent NodePath aliases) is an idempotent no-op: `pool_size` is ignored and nothing is appended, replaced, or rebuilt. Passing a different or missing proxy configuration, or a different scene, under an existing name logs an error and is rejected, leaving the existing pool, active nodes, payloads, and far visuals untouched. Register a new name instead.
### `spawn(archetype: StringName, position: Vector3, rotation_y: float) -> int`

Allocates a slot and returns its packed handle. The entity always starts in `"frozen"` state, at `position`, with yaw `rotation_y` (radians), **zero velocity**, and no entity payload (any payload previously associated with the recycled slot is cleared). `spawn()` never takes a node from the pool. An unregistered archetype logs an error and returns `0`; `0` is never a valid handle.

### `despawn(handle: int) -> bool`

Removes the entity and recycles its slot. If the entity is active, its node is disconnected from the watchdog and returned to the pool: `_bubble_lod_reset_state()` (if defined) runs first, the node is parked and reset to the archetype baseline, and the entity's payload is cleared without capturing active-node state. For a frozen or unsynced entity only the payload is cleared and the slot is recycled. Returns `false` for a stale, unknown, or already-despawned handle. Does **not** emit `entity_deactivated`.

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

### `set_entity_payload(handle: int, payload: Variant) -> bool`

Stores an opaque per-entity payload, keyed by generational handle. Returns `false` for an invalid/stale handle or a non-data payload (see [State hooks and payloads](#state-hooks-and-payloads)); in that case any previously stored payload is left unchanged. Passing `null` erases the payload; falsy non-null values (`false`, `0`, `""`, empty containers) are stored normally.

BubbleLOD does not interpret the payload. It is passed to `_bubble_lod_restore_state(payload, handle)` on activation and replaced by the result of `_bubble_lod_capture_state(handle)` when an active node deactivates, freezes, or is captured by `save_world()`. It is cleared by `spawn()`, `despawn()`, and `load_world()` (which installs the snapshot's payloads).

### `get_entity_payload(handle: int) -> Variant`

Returns the payload currently stored for a live handle, or `null` when the handle is invalid/stale or the entity has no payload. For an active entity this is the last stored/captured payload until the capture hook runs again.

### `query_radius(center: Vector3, radius: float) -> Array`

Returns an `Array` of integer handles for every live slot (frozen, active, or unsynced) whose position is within `radius` of `center`, inclusive. Negative radii return an empty array. Linear scan over capacity.

### `debug_stats() -> Dictionary`

| Key | Type | Meaning |
| --- | --- | --- |
| `active` | `int` | Slots in `"active"` state. |
| `frozen` | `int` | Slots in `"frozen"` state. |
| `unsynced` | `int` | Slots in `"unsynced"` state. |
| `far_visual` | `int` | Frozen entities currently streamed into the far-visual band, counted once per entity regardless of how many mesh layers its archetype has. |
| `total` | `int` | Live slots (`active + frozen + unsynced`). |
| `activations_last_tick` | `int` | Activations performed by the most recent tick. |
| `deactivations_last_tick` | `int` | Deactivations performed by the most recent tick. |
| `sim_ms_last_tick` | `float` | Wall-clock duration of the most recent tick, in milliseconds. |
| `pool_free` | `Dictionary` | Parked node count per archetype name: `{ &"wanderer": 256, ... }`. |

Counters are reset at the start of every tick, including ticks driven by `debug_force_tick()`.

### `debug_set_focus(position: Vector3) -> void`

Sets a manual focus point and marks it valid. A resolvable `player_path` takes priority over this value; the manual focus is used as a fallback.

### `debug_force_tick(delta: float) -> void`

Runs one full simulation tick immediately with the given `delta`, bypassing the accumulator and the 4-tick cap. It does **not** call `pull_active_positions()` first, so active-node transforms are not sampled before the tick. Intended for tests and tooling. Refused with an error log while a state hook is running.

### `set_profiling_enabled(enabled: bool) -> void`

Enables or disables optional stage profiling for the latest simulation tick. Enabling or disabling clears all recorded stage values. Disabled by default; while disabled, ticks perform no stage timing. Hooks may not call mutating manager APIs, but profiling toggles are diagnostic and are not guarded.

### `is_profiling_enabled() -> bool`

Returns whether stage profiling is currently enabled.

### `get_stage_profile() -> Dictionary`

Returns a `Dictionary` containing the latest tick's stage timings and work counters when profiling is enabled, or zeroed values when disabled. The method signature is unchanged, but Phase 2B-3 adds **24 additive keys** (12 detailed timing keys and 12 counter keys) to the returned Dictionary: the original 13 key names remain present and the Dictionary now contains 37 keys. This is an additive, script-visible data/API surface change; callers that enumerate every key will see the additions. No new method, property, or signal was added in Phase 2B-3.

The keys are:

| Key | Type | Meaning |
| --- | --- | --- |
| `enabled` | `bool` | Whether stage profiling is enabled. |
| `total_ms` | `float` | Whole-tick wall time (the same tick duration reported as `debug_stats()["sim_ms_last_tick"]`). |
| `integration_ms` | `float` | Frozen-slot integration pass. |
| `activation_scan_ms` | `float` | Full-capacity activation candidate scan. |
| `activation_sort_ms` | `float` | Candidate sort. |
| `node_acquire_ms` | `float` | Pool lookup/instantiation (`acquire_node()`) for attempted activations. |
| `activation_ms` | `float` | `activate_index()` calls: acquire-to-activate transition, watchdog, restore hook, `entity_activated`. |
| `deactivation_ms` | `float` | Deactivation pass: write-back, capture/reset hooks, parking, `entity_deactivated` (and `freeze_all_active()` on focus loss). |
| `far_collect_ms` | `float` | Full rebuild: band-list reset + archetype resolution + slot collection. Incremental: moving-list dirty/membership scan. Clean tick: 0. |
| `far_transform_bounds_ms` | `float` | Aggregate per-layer transform work for updated layers: transform calculation + buffer population + bounds. Clean tick: 0. |
| `far_upload_ms` | `float` | Aggregate far upload work for updated layers: capacity growth, `set_visible_instance_count()`, `set_buffer()`, `set_custom_aabb()`, and layer show visibility. Clean tick: 0. |
| `far_layers` | `int` | Far-visual layers updated during the latest tick (0 on a clean tick). |
| `far_entities` | `int` | Current frozen far-band entity count (same entity count as `debug_stats()["far_visual"]` after a tick, including clean ticks). |
| `far_reset_ms` | `float` | Full rebuild only: clearing per-archetype band lists/dense indices and counting configured far layers. |
| `far_archetype_resolve_ms` | `float` | Full rebuild (profiling split path): scanning frozen slots and resolving each slot's archetype/layer availability. |
| `far_slot_collect_ms` | `float` | Full rebuild (profiling split path): scanning frozen slots, distance test and pushing far-band indices through the resolution cache. |
| `far_layer_prepare_ms` | `float` | Full rebuild only: `ensure_far_instances()` and per-layer instance lookup. |
| `far_transform_ms` | `float` | Computing root/per-instance far basis and origin for rewritten entries (full or incremental dirty updates). |
| `far_buffer_populate_ms` | `float` | Writing the 12 transform floats per written/updated entry into the CPU far buffer. |
| `far_bounds_ms` | `float` | Full: computing per-instance AABBs/unions. Incremental: expanding retained conservative bounds for dirty entries. |
| `far_buffer_grow_ms` | `float` | Full rebuild only: buffer resize and `set_instance_count()` when layer capacity grows. |
| `far_visible_count_ms` | `float` | Full rebuild only: `set_visible_instance_count()` call per layer. |
| `far_buffer_upload_ms` | `float` | `MultiMesh.set_buffer()` call for each updated layer (always the full packed capacity buffer). |
| `far_aabb_update_ms` | `float` | `MultiMesh.set_custom_aabb()` call when bounds are rebuilt or expanded. |
| `far_visibility_ms` | `float` | Timed `set_visible()` calls during far update/hide. |
| `slots_scanned` | `int` | Slot capacity inspected by a full far collection scan; 0 on clean and membership-stable incremental ticks. |
| `frozen_slots_scanned` | `int` | Full rebuild: frozen-state slots inspected in capacity scan. Incremental: moving frozen slots inspected. Clean: 0. |
| `dirty_entities` | `int` | Entities updated for far output this tick: 0 on a clean tick, dirty far members on incremental updates, or all far members on a full rebuild. |
| `far_layers_total` | `int` | Configured far layers across all archetypes. |
| `transforms_written` | `int` | Far instance transforms written across updated layers. |
| `multi_mesh_uploads` | `int` | `set_buffer()` bulk upload calls. |
| `aabb_updates` | `int` | `set_custom_aabb()` calls. |
| `buffer_reallocations` | `int` | Layer buffer capacity growth events during the tick. |
| `buffer_capacity` | `int` | Sum of instance capacities of updated layers (includes hidden tail capacity; 0 on a clean tick). |
| `buffer_upload_bytes` | `int` | Bytes in buffers passed to `set_buffer()` (`buffer.size() * 4`). |
| `visibility_writes` | `int` | Instrumented `set_visible()` calls that actually changed a layer's visibility state. Redundant calls on layers already in the requested state are skipped, so this currently equals `visibility_changes`. |
| `visibility_changes` | `int` | Instrumented `set_visible()` calls that changed a layer's visible state (currently identical to `visibility_writes`). |

Stage timings are per-tick values overwritten each tick; the stages exclude focus resolution and small bookkeeping. The three aggregate `far_*_ms` fields are the sums of their detailed leaf fields (with profiling overhead included); leaf fields are only collected while profiling is enabled. Ticks with stage profiling disabled execute no profiling clock calls and keep the single-pass production loops. Profiling-enabled full rebuilds use an archetype-resolution cache pass and 256-entity chunked transform/populate/bounds passes; profiling-enabled incremental updates also use 256-entity chunked loops after root-transform caching. Clean unchanged ticks perform no far collection, transform, bounds, buffer upload, AABB write or visibility write. Detailed timings are diagnostic comparisons, not production frame timings. See [Stage profiling](architecture.md#stage-profiling) for measurement notes.

### `save_world(path: String) -> Error`

Writes a version 2 snapshot of the whole world: archetypes, slot metadata, position/velocity planes, free list, and an optional per-entity payload section. Before serializing, `_bubble_lod_capture_state(handle)` runs on each active node that defines it and the active nodes' global positions and global yaw are written back, so a save taken mid-bubble preserves both transform and gameplay state. Active nodes stay active in the live world. Nodes themselves are not serialized: ACTIVE slots become FROZEN in the file, so a successful `load_world()` always resumes with zero active nodes. Stored payloads are encoded with Godot's binary Variant serializer (`var_to_bytes()`) in slot-index order, with at most one record per live slot.

The snapshot is written to a sibling `.tmp` file, flushed, closed, and renamed over the target, so a crash or full disk leaves the previous save intact. Returns `OK`, `ERR_INVALID_PARAMETER` for an empty path, `ERR_OUT_OF_MEMORY` if a payload cannot be encoded or the snapshot cannot be built, `ERR_BUSY` when called from inside a state hook, or a `FileAccess`/rename error (`ERR_FILE_CANT_OPEN`, `ERR_FILE_CANT_WRITE`) on failure.

### `load_world(path: String) -> Error`

Reads and validates a version 1 or version 2 snapshot produced by `save_world()`. Version 1 snapshots load with no payloads; version 2 snapshots restore their payload records. The registered archetype set must match the snapshot exactly (same names; order and internal ids are remapped).

Validation happens before anything is committed. In addition to magic, version, size, checksum, slot metadata, and free-list checks, every payload record must name a distinct live slot and decode to a non-null, data-only Variant. Returns `OK`, `ERR_INVALID_PARAMETER` for an empty path, `ERR_FILE_CANT_OPEN`/`ERR_FILE_CANT_READ` for I/O failures, `ERR_FILE_UNRECOGNIZED` for a bad magic or unsupported version, `ERR_FILE_CORRUPT` for a bad checksum/size, inconsistent slot metadata, a malformed or non-data payload record, or a file larger than the 512 MiB load limit, `ERR_INVALID_DATA` for an archetype mismatch, and `ERR_BUSY` when called from inside a state hook. On any error the running world is left untouched.

On success, existing active nodes are parked into their pools (running `_bubble_lod_reset_state()` on each), the current payload map is discarded, the loaded state is committed, and the loaded payloads become the new payload map. Loaded entities start frozen or unsynced; their payloads are delivered to `_bubble_lod_restore_state()` when they next activate.

## Signals

| Signal | Arguments | When |
| --- | --- | --- |
| `entity_activated` | `index: int, generation: int, node: Node3D` | After a pooled node is reparented, positioned with the slot position/yaw (root pitch/roll/scale, visibility, and process mode reset to the archetype baseline), marked active, connected to the watchdog, and `_bubble_lod_restore_state()` has run. Emitted from inside the tick. |
| `entity_deactivated` | `index: int, generation: int` | After the node's position/yaw are written back, `_bubble_lod_capture_state()` and `_bubble_lod_reset_state()` have run, the node is parked and reset to the archetype baseline, and the slot is marked frozen. Emitted from inside the tick. |
| `pool_exhausted` | `archetype: StringName` | Activation could not obtain a node because `pool_allow_grow` is `false`, `pool_max_size` is reached, or instantiation failed. Emitted at most once per archetype per tick. |
| `focus_lost` | none | A previously resolvable `player_path` node disappeared. All active entities are frozen (hooks run and `entity_deactivated` is emitted for each) before the signal is emitted. Emitted once per loss, not on startup with a bad path. |

`index` and `generation` are the two halves of a handle: `handle == (generation << 32) | index`. Signals are not emitted for `despawn()`, and the watchdog path deliberately does not emit `entity_deactivated`.

## Handles

Handles are packed signed 64-bit integers:

```text
handle = (generation << 32) | index
```

- `index` is the slot, reused through a free list.
- `generation` starts at `1`, increments on despawn, and is masked to 31 bits (`0x7FFFFFFF`); zero is skipped, so the packed value always stays positive and fits a GDScript `int`.
- `despawn()`, `get_state()`, `set_entity_velocity()`, `set_entity_payload()` and `get_entity_payload()` validate both index and generation. A stale handle is rejected (`false` / empty `Dictionary` / `null`) instead of aliasing a recycled entity.

## State hooks and payloads

Pooled nodes are reused across entities of the same archetype. BubbleLOD resets what it owns (root transform, visibility, process mode) before reuse, but it cannot know an archetype's script fields, child nodes, animation players, physics state, or particles. An optional script on the archetype scene root can implement up to three **duck-typed hooks** (matched by method name; no base class is required):

| Hook | Called when | Contract |
| --- | --- | --- |
| `_bubble_lod_capture_state(handle: int) -> Variant` | Before an active node leaves the bubble (deactivation/freeze, including focus loss) and during `save_world()` for each active node. | Return a data-only payload for the entity, or `null` to leave the entity without a payload (any stored payload is cleared). If the node has no such method, the stored payload is left unchanged. Returning a non-data value logs an error and clears the stored payload. |
| `_bubble_lod_reset_state() -> void` | Every time a node returns to the pool: deactivation, freeze, focus loss, `despawn()` of an active entity, and when `load_world()` parks current active nodes. | Reset all game-owned state on the node to the same defaults as a fresh archetype instance: script fields, child transforms, animation players, particles, timers, physics bodies, audio. BubbleLOD resets the root transform, visibility, and process mode afterwards. |
| `_bubble_lod_restore_state(payload: Variant, handle: int) -> void` | On activation, after the node is positioned and marked active, before `entity_activated` is emitted. | Apply the entity's stored state (including entity-specific pitch/roll/scale if needed) and re-bind gameplay references. `payload` is the stored payload or `null`. |

### Order and ownership

On activation:

1. The node is taken from the pool or freshly instantiated and reparented to the manager.
2. Root visibility and process mode are reset to the archetype baseline, and the node is made `top_level`.
3. The global transform is set to the archetype baseline basis rotated about world Y by `slot yaw − baseline yaw`, at the slot position. This resets root pitch/roll/scale to the archetype baseline and applies the slot yaw.
4. The slot is marked `ACTIVE`, the node is recorded, and the watchdog is connected.
5. `_bubble_lod_restore_state(payload, handle)` runs if defined.
6. `entity_activated` is emitted.

On deactivation, freeze, or focus loss:

1. The active node's `global_position` and global yaw are written back to the slot.
2. The watchdog is disconnected; `_bubble_lod_capture_state(handle)` runs and stores or replaces the payload.
3. `_bubble_lod_reset_state()` runs if defined.
4. The node is reparented to `PoolRoot`, hidden, set to `PROCESS_MODE_DISABLED`, cleared of `top_level`, and reset to the archetype baseline transform.
5. The slot is marked `FROZEN`; `entity_deactivated` is emitted.

On `despawn()` of an active entity, steps 3–4 run but active state is **not** captured (step 2 is skipped), the payload is cleared, and `entity_deactivated` is not emitted. `save_world()` captures active positions/yaw and payloads without deactivating. `load_world()` clears the current world (running the reset hook on active nodes without capturing) and then installs the snapshot.

**Transform ownership.** BubbleLOD owns slot position (x, y, z) and global yaw (`rot_y`). While active, gameplay may move or rotate the node freely; the manager reads `global_position` (each physics frame and before save) and global yaw (at deactivation/save) without writing active transforms per frame. An untouched root basis keeps the slot yaw exactly, including when the archetype baseline has non-uniform scale; if gameplay changes the root basis, the global yaw is read from the node's global rotation. Per-entity pitch, roll, and scale, and any other root or child state, are **not** persisted automatically: activation resets root pitch/roll/scale, visibility, and process mode to the archetype baseline captured when the archetype was registered from a fresh scene instance. Entities that need per-entity values must capture and restore them through the hooks.

### Payload contract

Payloads must be data-only Variants so they can be saved with Godot's binary Variant serializer:

- **Allowed:** `null`, `bool`, `int`, `float`, `String`, `StringName`, `NodePath`, math/geometry built-ins (`Vector2/3/4`, `Vector2i/3i/4i`, `Rect2`, `Rect2i`, `Plane`, `Quaternion`, `AABB`, `Basis`, `Transform2D`, `Transform3D`, `Projection`, `Color`), packed arrays, `Array`, and `Dictionary` whose elements, keys, and values are themselves data-only.
- **Rejected:** `Object` and derived types (`Node`, `Resource`, `RefCounted`, ...), `Callable`, `Signal`, `RID`, and cyclic containers. Containers are validated recursively with a 64-level depth limit and a 1,000,000-value budget.

`set_entity_payload()` rejects a non-data payload with an error log and returns `false`, leaving the existing payload unchanged. A capture hook that returns a non-data payload logs an error and clears the stored payload. `load_world()` rejects any payload record that decodes to `null` or a non-data value as `ERR_FILE_CORRUPT` before committing.

**Reentrancy.** Hooks run synchronously inside a transition. While any hook is executing, `register_archetype()`, `spawn()` (returns `0`), `despawn()` (`false`), `set_entity_velocity()` (`false`), `set_entity_payload()` (`false`), `debug_force_tick()`, `save_world()` (`ERR_BUSY`), and `load_world()` (`ERR_BUSY`) are refused with an error log. Read-only queries such as `get_state()`, `get_entity_payload()`, `query_radius()`, and `debug_stats()` remain available. Keep hooks fast and limit them to the node's own state.

**Memory.** Payloads are kept in a sparse per-slot store, so entities without a payload have no payload storage; the SoA arrays carry no payload field.

**Save/load scope.** Entity position, velocity, yaw, slot metadata, archetype names, and data-only payloads are saved; nodes, child node state, physics bodies, animation playback, archetype scenes, and pool contents are not. Hooks plus payloads are the way to make game-owned state survive deactivation and save/load. The whole file, including payloads, must fit the 512 MiB load limit.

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
- **Active nodes are authoritative.** Each physics frame `_physics_process()` pulls `global_position` from every active node into the SoA position plane. The manager never writes active transforms per frame; gameplay scripts may move the node freely between transitions.
- **Baseline reset on activation.** Activation sets slot position and yaw; root pitch/roll/scale, visibility, and process mode reset to the archetype root baseline captured at registration. Per-entity values belong in the hooks/payload.
- **Deactivation write-back** captures `global_position` and global yaw only, after running the capture hook. Other node properties are not sampled; game-owned state must be captured by `_bubble_lod_capture_state()`.
- **Pool reuse is deterministic.** The reset hook runs and the node is parked hidden, disabled, non-top-level, at the archetype baseline transform before entering the pool.
- **Activation requires a tick.** Spawning inside the activate radius does not create a node immediately; the next tick (or `debug_force_tick()`) performs the transition.
- **Save/load never restores nodes.** A loaded entity is frozen or unsynced; it takes a pooled node on the next tick if it is inside the bubble. Its payload is kept and passed to the restore hook at that activation.
- **Archetype scenes are immutable.** Register each scene once; same-scene re-registration is a no-op and different-scene replacement is refused.
- **Pause policy.** `simulate_when_paused = false` (default) skips `_physics_process()` while paused or at `time_scale == 0`; `debug_force_tick()` ignores both.
- **Focus loss.** If `player_path` resolved on an earlier tick and the node is later freed/removed, the next tick parks every active node (capturing and resetting state), freezes those entities, emits `entity_deactivated` per entity, then emits `focus_lost`. A path that was never valid only skips transitions.
- **Far-visual band.** See [Far-visual band](#far-visual-band) below. The band is visual only: band entities still have no nodes or gameplay logic. Active and unsynced slots are excluded, and a zero/disabled radius hides every far layer.
- **Stage profiling.** Disabled by default; `set_profiling_enabled(true)` records the stages listed under [`get_stage_profile()`](#get_stage_profile---dictionary) for the latest tick. Disabled builds pay only boolean flag checks.

## Far-visual band

For each archetype, `register_archetype()` collects every **visible static `MeshInstance3D`** in the archetype scene (pre-order; a hidden mesh or hidden subtree is skipped). Each visible mesh becomes one far layer with a `MultiMeshInstance3D` and its own transform buffer. The first layer is named `FarVisual_<archetype>`, later layers `FarVisual_<archetype>_2`, `_3`, and so on. The common single-mesh archetype therefore has one layer.

Authored far proxies are optional and are registered with a relative-path map (the key is relative to the archetype scene root; use `.` when the root itself is the visible mesh):

```gdscript
sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256, {
    NodePath("."): preload("res://WandererFarProxy.tres"),
})
```

Missing entries fall back to the source mesh for that layer, and active nodes always render the original scene. See `register_archetype()` above for the full validation, material-authority and bounds contract.

Each layer captures:

- the mesh instance's accumulated transform relative to the archetype root, through all intervening `Node3D`s (if the root itself is the mesh, the relative transform is identity because the root baseline is applied separately);
- its mesh and complete per-surface material setup. By default the source mesh is used; an explicitly mapped `far_proxies` mesh replaces it for this layer only (unmapped layers keep source fallback). Source-resolved `get_active_material(i)` values are authoritative per surface, including `null`: matching proxy/source surface materials reuse the mesh, a single shared valid material uses layer `material_override`, and differing per-surface materials (or an all-null source against proxy embedded materials) bake/clear them on a private mesh copy without mutating the authored proxy. `material_overlay` is copied from the source `MeshInstance3D` to the layer node. Bounds come from the final rendered mesh's `get_aabb()`;
- per tick, the layer's instances use `Transform3D(root_basis.rotated(UP, slot_yaw - archetype_baseline_yaw), slot_position) * layer_transform`, which matches the active node's `MeshInstance3D.global_transform` when the root basis is left at its activated state.

Far-band output is dirty-tracked, not unconditionally rewritten every tick:

- On **clean ticks** (valid retained membership, no dirty moving far members and no structural invalidation), the manager reuses its retained `MultiMesh` buffers, `visible_instance_count` and custom AABBs. No far-slot scan, transform/populate, `set_buffer()`, custom-AABB or visibility write occurs.
- On **membership-stable dirty updates**, only FROZEN moving far members that are dirty are rewritten into each affected layer's growable `PackedFloat32Array`; each affected layer still performs one full packed-capacity `MultiMesh.set_buffer()` call (there is no partial GPU sub-buffer upload API), expands its conservative bounds, and updates `custom_aabb` only when the uploaded bounds changed. Layer capacity doubles as needed and `visible_instance_count` hides the unused tail.
- On **full rebuilds** (first update, focus or radius changes, spawn/despawn, activation/deactivation/unsynced transitions, new archetype registration, load/clear world, moving membership crossings, external layer deletion/hiding/recreation, bounded-bounds refresh, invalid dense state), membership and exact per-layer bounds are recomputed, every band member is written into every layer, and the buffer/custom AABB/visibility are refreshed.

Each layer's `MultiMesh.custom_aabb` is the exact union of that layer's transformed mesh AABBs over the band entities on full rebuilds and a conservatively expanded union between them (using the actual mesh extents and transforms, plus a 0.01 epsilon), so offset, large, or scaled meshes are not culled by a fixed root-position margin. `debug_stats()["far_visual"]` counts band entities once per entity, not once per layer.

Far instances disable shadows and GI. The far band uses the authored baseline scene state: runtime changes to child transforms, child visibility or animation while entities are active are not mirrored. **Not represented in the far band:** skinned/animated mesh deformation, blend shapes, `CPUParticles3D`/`GPUParticles3D`, CSG, sprites and other non-`MeshInstance3D` visuals; registering a skinned mesh or a mesh with blend shapes logs a warning. Author an explicit combined mesh (or accept the static bind-pose mesh) if distant silhouettes must match such scenes exactly.

**Dirty tracking and clean ticks.** The manager keeps a runtime-only slot-to-dense-index membership map (intended invariant: each slot belongs to at most one archetype's `far_indices` at a unique dense index; every entry is a live FROZEN in-band member of the owning archetype; dense indices stay valid until structural invalidation or a full rebuild). Unchanged/no-op ticks with valid layer nodes skip all far-slot scanning, transforms, bounds, uploads and AABB/visibility work. When only FROZEN far members with non-zero velocity move while membership is stable, only those dirty members are rewritten (once per affected layer, reusing each root transform across layers) and each affected layer still performs one full-buffer `MultiMesh.set_buffer()` call; this is not a partial GPU sub-buffer upload. Structural changes (spawn/despawn, activation/deactivation/unsynced, focus or radius changes, new archetype registration, load/clear world, moving membership boundary crossings, external far-layer deletion/recreation, invalid dense state) force the full rebuild fallback. Bounds are recomputed exactly on full rebuilds and expanded conservatively for dirty updates, with an exact recompute triggered after 600 dirty updates or when the conservative diagonal exceeds twice the last exact diagonal. Active node teleports/restores/callbacks are reflected when the node deactivates (full rebuild captures its written-back position/yaw); post-integration velocity changes defer moving-slot retirement until the tick's far update consumes the moved slot; all frozen position/yaw/state mutation paths invalidate or refresh the runtime tracking.

**Debug-only invariant validation (limited scope).** `validate_far_membership_invariant(p_focus)` is compiled only under `DEBUG_ENABLED` and asserted with `DEV_ASSERT` after a full rebuild in debug-enabled builds (`template_debug`/CI debug builds); `template_release` builds compile it out. It costs O(capacity + far-band members + archetypes). It checks that `far_dense_index_` has capacity size, counts positive dense entries, and iterates each archetype's listed `far_indices` to verify capacity bounds, `FROZEN` state, owning-archetype metadata, exact unique dense-index back-reference, shared finite in-band membership, and equality between listed member count and positive dense-entry count. It is one-directional: it does not scan every `FROZEN` slot to prove that an in-band slot missing from `far_indices` is absent, and it is not called after incremental dirty updates. It does not validate uploaded buffer values, counters, layer transform/mesh/material state, `custom_aabb` or visibility, and passing it is not proof that the incremental-update algorithm is correct. Runtime tests (T26/T28 and dirty/motion parity), source-level reasoning and a separate moving-slot debug assertion (`validate_moving_slot_invariant()` after moving-list compaction/prune/reset changes) complement it. `DEV_ASSERT` traps on failure rather than silently recovering.

**External far-layer node operations.** The clean/incremental structural check resolves the layer node through its stored `ObjectID` and checks queued-for-deletion state, the node's local `is_visible()` flag, retained `MultiMesh`/bounds presence and capacity. It does not check the node's parent, whether it is inside the tree, or `is_visible_in_tree()`.

- Freeing or queue-freeing a far-layer node is detected (null or queued). On a later full rebuild with far members, `ensure_far_instances()` creates a replacement `MultiMeshInstance3D` under the manager; when membership is empty, recreation is deferred until a non-empty rebuild. Directly setting a populated layer's local `visible = false` is detected and restored by the next full rebuild; re-showing a layer while membership is empty is detected and hidden again.
- External reparenting or detaching a live far-layer node is unsupported and is not automatically detected or repaired. The manager does not reattach it; if it remains locally visible and not queued for deletion, the fast path may continue to treat it as valid, and a full rebuild updates the same node rather than creating or reparenting a replacement. Hiding via an ancestor or by reparenting is likewise not detected by the local `is_visible()` check. If the node is later freed or queued for deletion, the supported deletion path applies.
- Arbitrary external mutations of retained MultiMesh internals (`set_buffer` contents, `visible_instance_count`, `custom_aabb`) are not detected on clean ticks. A later full rebuild overwrites buffer contents, `visible_instance_count` and custom AABB; an incremental upload affecting that layer also writes the retained full CPU buffer and, when retained bounds changed, the guarded custom AABB. Replacing a layer node's `multimesh`, mesh or material resources, or changing authored scene/proxy configuration, is not repaired by same-archetype re-registration (an idempotent no-op) or by rejected re-registration; use a new archetype name/world or a fresh manager. No explicit resync API is added.

**Non-finite inputs (intentional defensive behavior).** A non-finite resolved focus (finite check on a resolved player node's global position or on debug focus; a resolved non-finite player focus returns unresolvable without falling back to debug focus) is treated as unresolvable: transitions are skipped and far visuals are hidden; repeated no-focus ticks perform only the O(layers) read-only local visibility inspection described above. Frozen integration still runs before focus resolution. A later resolvable finite focus invalidates/reconciles and rebuilds finite members. `far_band_contains()` requires finite slot yaw, finite squared distance and `activate_sq < dist_sq <= far_sq`, so FROZEN non-finite positions are excluded from far membership and the activation scan never activates a slot with non-finite distance. A non-finite slot yaw alone is excluded from far membership, but it is not checked by the activation scan (which tests position distance only). An ACTIVE slot with a non-finite position fails the finite within-deactivate-radius keep condition and deactivates on its next tick with a resolvable focus. A non-finite velocity is considered non-zero by `v != 0.0f`, so the slot remains in the moving-slot list and incurs moving-list scan bookkeeping; integration makes its position non-finite, the shared predicate excludes it from far membership, and it produces no far transform/upload/AABB work. T28 exercises NaN position/yaw/velocity/focus and finite-focus recovery; the same `std::isfinite` checks cover +/-Infinity, but +/-Infinity is not separately exercised by the retained tests. This is defensive handling of reachable non-finite inputs, not a claim that all non-finite state is sanitized. Layer-node local visibility remains the source of truth for hiding: load/clear reset and disabled/no-focus paths inspect `is_visible()`, hide any layer re-shown by external code or lifecycle hooks, and skip redundant `set_visible()` calls on layers already hidden. Save format version 2 is unchanged because this tracking is runtime-only.
