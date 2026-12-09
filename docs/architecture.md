# Architecture — as implemented

This document describes `src/bubble_lod_manager.cpp`, `src/sim_state.cpp`, and `src/bubble_lod_config.h` as they exist in the repository. The design intent lives in [`plan/bubble_lod_plan_v2.md`](../plan/bubble_lod_plan_v2.md); where the two differ, this document follows the code.

## Tier model

Every entity owns exactly one slot in `SimState`, regardless of tier.

| State | Code | Representation | Advanced by |
| --- | --- | --- | --- |
| `FROZEN` | `0` | Flat numeric planes only; no node | `pos += vel * dt` inside each simulation tick |
| `ACTIVE` | `1` | A pooled `Node3D` parented under the manager | Gameplay scripts; the manager pulls the node's `global_position` back into the plane each physics frame |
| `UNSYNCED` | `2` | Slot exists, but its node was freed externally | Nothing; awaits reconciliation by re-activation |
| `FREE` | `0xFF` | Recycled slot on the free list | — |

`UNSYNCED` entities are eligible for activation in the same pass as `FROZEN` ones, so an entity whose node was deleted while the focus stayed inside the bubble simply receives a fresh pooled node on the next tick.

## SoA layout (`SimState`)

Hot planes, indexed by `slot * 3`:

```cpp
std::vector<float> pos3_;        // capacity * 3, (x, y, z) interleaved
std::vector<float> vel3_;        // capacity * 3, (x, y, z) interleaved
std::vector<uint8_t> state_codes_; // capacity, mirrored from cold_[i].state
```

`state_codes_` is a byte-per-slot mirror of the cold state field. It exists so the Rust FFI can read state without walking the cold slab or converting anything per tick. `SimState::set_state()` writes both copies.

Cold slab (`std::vector<ColdMeta> cold_`), touched only on transitions and queries:

| Field | Type | Notes |
| --- | --- | --- |
| `generation` | `uint64_t` | Starts at 1, incremented on despawn, masked to 31 bits |
| `spawn_serial` | `uint64_t` | Monotonic per spawn; deterministic activation tie-break |
| `archetype_id` | `uint32_t` | Index into the archetype name table |
| `node_oid` | `ObjectID` | Active node association; never a raw pointer |
| `target` | `uint32_t` | Reserved; currently always 0 |
| `health` | `uint16_t` | Reserved; currently always 100 |
| `state` | `uint8_t` | `FROZEN` / `ACTIVE` / `UNSYNCED` / `FREE` |
| `rot_y` | `float` | Authored yaw, refreshed from the node on deactivation |

`free_indices_` recycles slots. Capacity starts at 0 and doubles from 256 when the free list empties, so growth reallocates all planes and invalidates any cached plane pointers.

### Handles

```text
handle = (generation << 32) | index
```

Generation is always `>= 1` and masked with `0x7FFFFFFF`, so the sign bit of the `int64_t` is never set. `validate_handle()` rejects non-positive handles, out-of-range indices, `FREE` slots, and generation mismatches. This is what makes `despawn()` / `get_state()` safe against recycled slots.

## Lifecycle

### Spawn

`spawn()` looks up the archetype id, then `SimState::spawn()` takes a slot from the free list (growing if empty), writes position and yaw, zeroes velocity, resets health/target, assigns a fresh `spawn_serial`, sets `FROZEN`, and returns the handle.

Spawn never acquires a pool node. Ten thousand spawns cost ten thousand slot writes, not ten thousand instantiations. Whether an entity is inside the bubble is irrelevant at spawn time; activation is a tick-time decision.

### Tick order

`run_tick(delta)` performs, in order:

1. Reset `activations_last_tick_` / `deactivations_last_tick_`; start the wall-clock timer.
2. Integrate every `FROZEN` slot (`pos += vel * delta`), either in the C++ loop or via the Rust `sim_tick` FFI.
3. Resolve the focus (`player_path` node first, `debug_set_focus()` fallback). If neither is available, record `sim_ms_last_tick_` and return — no transitions, but kinematics already advanced.
4. **Deactivation pass** over the active map (before activation).
5. **Activation pass** over all slots in `FROZEN` or `UNSYNCED` state.
6. Record `sim_ms_last_tick_`.

### Activation

Candidates are collected in a linear scan: any slot whose state is `FROZEN` or `UNSYNCED` and whose squared distance to the focus is `<= activate_radius²`. They are sorted by:

1. `distance_sq` ascending,
2. `spawn_serial` ascending (oldest spawn wins ties),
3. slot index ascending.

The spawn serial is what makes activation order stable when recycled slots produce identical distances; without it, ordering would depend on free-list history.

Candidates are consumed until `spawn_budget_per_frame` activations succeed. For each, `acquire_node()` pops the back of that archetype's pool (skipping stale or queued-for-deletion entries), or instantiates a new node when `pool_allow_grow` is `true`. The candidate's state is re-checked first, because a synchronous signal handler from an earlier activation may have despawned or deactivated it. The node is then:

- reparented to the manager (from `PoolRoot` or wherever it currently is),
- set to `PROCESS_MODE_INHERIT` and made visible,
- marked `top_level`,
- positioned with `set_global_position(sim position)`,
- rotated by the slot's yaw **as a delta** on its current basis, preserving the node's pitch/roll and scale,
- recorded in `active_by_index_` and in `node_oid`,
- marked `ACTIVE`,
- connected to the `tree_exiting` watchdog,
- announced with `entity_activated(index, generation, node)`.

### Deactivation

The deactivation pass iterates a snapshot of `active_by_index_`. A missing `ObjectID` target is treated as external deletion (`mark_unsynced`, drop from the map). Otherwise the entity is kept if `distance_sq <= deactivate_radius²`.

For an entity beyond the exit radius, the manager writes `global_position` and global yaw back into the slot, disconnects the watchdog, parks the node (returning it to the archetype pool), sets the slot `FROZEN`, removes it from the active map, and emits `entity_deactivated(index, generation)`.

The asymmetric comparisons (`<= activate`, `> deactivate`) plus the 150/180 defaults implement the hysteresis band.

## Pooling

Pools are `std::vector<ObjectID>` per archetype. `register_archetype()` pre-instantiates `pool_size` nodes, parking each immediately. `release_node()` reads the slot's `archetype_id` **before** the slot is recycled and pushes the node's `ObjectID` back onto that archetype's vector. `acquire_node()` resolves each ID through `ObjectDB::get_instance()`, discarding stale entries and skipping nodes queued for deletion — a parked node freed externally cannot become a dangling pointer.

Parked nodes are:

- parented under a manager-owned `Node` child named `PoolRoot` (created lazily),
- hidden (`set_visible(false)`),
- `PROCESS_MODE_DISABLED`.

`pool_allow_grow = false` turns an empty pool into a failed activation: `pool_exhausted(archetype)` is emitted at most once per archetype per tick, deduplicated through `exhausted_scratch_`, and the candidate is skipped. With growth enabled there is no hard cap — the manager instantiates as needed. Instantiation failure (null scene, non-`Node3D` root) is also reported as exhaustion.

### World-space active transforms

`BubbleLODManager` extends `Node`, not `Node3D`, so a `Node3D` child would inherit an identity transform and could additionally sit under a transformed ancestor. Active nodes are therefore set `top_level`, making their transforms world-space regardless of where the manager lives in the scene tree. Yaw is applied as a delta on the node's current basis, so the node's pitch/roll and scale survive activation.

## Watchdog

`connect_watchdog()` creates a `Callable` from `_on_node_tree_exiting` bound to the slot index **and generation** and connects it to the node's `tree_exiting` signal with `CONNECT_ONE_SHOT`; the `Callable` is stored in `watchdog_by_index_` so it can be disconnected precisely. The generation check makes a stale connection harmless if the slot was recycled before the signal fired.

If the signal fires without the manager initiating it:

- the slot is marked `UNSYNCED` and its `ObjectID` cleared,
- the entry is erased from `active_by_index_` and `watchdog_by_index_`,
- **no position is written back** and **no `entity_deactivated` is emitted**.

Two guards keep teardown safe:

- `shutting_down_` is set in `NOTIFICATION_PREDELETE` and in the destructor, so callbacks during manager destruction are ignored.
- `despawn_in_progress_` is set around the reparent inside `park_node()`, so the `tree_exiting` caused by reparenting does not masquerade as external deletion.

`pull_active_positions()` also re-checks `ObjectDB::get_instance()` each frame as a defensive path for a missed notification.

Active nodes must not be reparented by gameplay: leaving the tree is treated as external deletion, so the entity becomes `UNSYNCED` while the old node stays alive under its new parent. The manager will activate a fresh pooled node for that slot on a later tick.

## Far-visual band

`far_visual_radius` (default 450 m, 0 disables) adds an optional T1 tier. For each archetype, `register_archetype()` extracts the first `MeshInstance3D` from the scene (including children), remembers its mesh, first active material, and local scale, and lazily creates one `MultiMeshInstance3D` whose instance capacity grows with the band population. The instance is `top_level` so transforms are world-space even when the manager is nested.

At the end of each tick, `update_far_visuals(focus)` scans frozen slots and writes `Transform3D(yaw * archetype_scale, position)` for those with `activate_radius < dist <= far_visual_radius`. Transforms are packed into a growable `PackedFloat32Array` and uploaded with one `MultiMesh.set_buffer()` per archetype; the instance capacity doubles as needed and `visible_instance_count` hides the unused tail, so a tick uploads one buffer instead of one call per instance. The MultiMesh is one draw call per archetype; band entities remain node-less and have no gameplay logic. Active and unsynced slots are excluded, and a zero/disabled radius hides every far instance. Far instances disable shadows and GI and receive a per-tick `custom_aabb` covering the band, avoiding runtime AABB recalculation and shadow/GI passes.

## Tick loop

`_physics_process(delta)`:

1. Return immediately if `shutting_down_`.
2. Return if `simulate_when_paused` is `false` and the SceneTree is paused or `Engine.time_scale == 0`.
3. `pull_active_positions()` — active node transforms are authoritative.
4. `accumulator_ += delta`; while `accumulator_ >= 1 / sim_tick_hz` and fewer than **4** steps have run, subtract one period and call `run_tick(period)`.
5. If `accumulator_ > 4 * period`, reset it to 0 to avoid a spiral of death after a stall.

The tick delta is always the exact period, not the frame delta, so simulation time is quantized to the tick rate. `sim_tick_hz` is re-clamped to `>= 1` here as well as in the setter.

`run_tick()` also tracks whether the configured `player_path` was ever resolvable. If it was valid and then disappears, the tick advances far-field kinematics, parks every active node, freezes those slots, emits `entity_deactivated` for each, then emits `focus_lost` and returns without running the activation pass. A path that has never resolved only skips transitions (it does not emit the signal on startup).

## Build profiles

`src/bubble_lod_config.h` defines `BUBBLE_LOD_PROFILE_CPP` (1) and `BUBBLE_LOD_PROFILE_RUSTCORE` (2). `BUBBLE_LOD_ACTIVE_PROFILE` defaults to `1` under an `#ifndef` guard, so plain builds and IDE tooling need no extra defines.

| Profile | SCons flag | Tick implementation |
| --- | --- | --- |
| `cpp` (default) | `simulation_profile=cpp` | Inline loop over `capacity`, skipping non-`FROZEN` slots |
| `hybrid` | `simulation_profile=hybrid` | Calls `sim_tick(...)` from `rust/src/lib.rs` |

For `hybrid`, `SConstruct` runs `cargo build --release --manifest-path=rust/Cargo.toml`, appends `rust/target/release` to `LIBPATH`, links `bubble_lod_core` plus per-OS Rust runtime libraries (Windows: `advapi32 bcrypt kernel32 ntdll synchronization userenv ws2_32`; Linux: `pthread dl`; macOS: none), and defines `BUBBLE_LOD_ACTIVE_PROFILE=2`.

Profile flags are applied to a clone of the godot-cpp environment, not to the godot-cpp environment itself. The define therefore changes only the extension's own sources; switching `simulation_profile` recompiles `src/*.cpp` and relinks, rather than rebuilding all of godot-cpp.

The FFI contract is flat and allocation-free:

```cpp
extern "C" void sim_tick(float *pos, const float *vel, const uint8_t *state,
                         uint64_t count, float dt);
extern "C" uint32_t sim_core_version(); // returns 1
```

`pos` and `vel` are `count * 3` interleaved floats; `state` is `count` bytes where `0` means integrate and `1`/`2` mean skip. `sim_core_version()` is called from `_ready()` under the hybrid profile; a value other than `1` logs an error.

## Persistence

`save_world()` / `load_world()` use a single little-endian blob produced by `SimState::serialize()`:

```text
u32 magic "HYSM" | u32 version | u64 payload_size | u64 FNV-1a payload checksum
u32 capacity | u32 alive_count | u64 next_spawn_serial
u32 archetype_count | (u32 utf8_len, bytes)*
u32 slot_count (= capacity)
  per slot: u64 generation | u64 spawn_serial | u32 archetype_id | u32 target
            u16 health | u8 state | f32 rot_y | 3x f32 position | 3x f32 velocity
u32 free_count | u32 free_index*
```

The payload is validated in full before anything is committed. Checks run on magic/version, payload size, checksum, slot count, generation range, state codes, archetype ids, `alive_count`, and the free-list set. A claimed capacity must also fit its minimum 55-byte slots in the remaining payload, so a tiny crafted file cannot trigger large allocations. A corrupt snapshot returns `ERR_FILE_CORRUPT` and leaves the running world untouched; an unknown magic/version returns `ERR_FILE_UNRECOGNIZED`. T19 fuzzes the parser with truncations, bit flips, byte overwrites, and a crafted capacity bomb.

ACTIVE slots are serialized as FROZEN after active node transforms are read back, so nodes are never part of a save and `save -> load -> save` is byte-identical. On load, existing active nodes are parked into their old archetype pools, the loaded `SimState` is moved in, and runtime archetype ids are remapped by name. All loaded entities therefore start in the frozen/unsynced tiers and re-activate through the normal bubble logic.

`save_world()` writes a sibling `<path>.tmp`, flushes and closes it, then renames it over the target. A crash or full disk leaves the previous save intact; `DirAccess::rename_absolute` provides atomic replacement on the same filesystem (not guaranteed durability across power loss).

## Threading

Everything runs on the main thread: `_physics_process`, `run_tick`, instantiation, reparenting, signal emission, and `debug_force_tick()`. There are no locks, no `WorkerThreadPool` usage, and no cross-thread state. Scene-tree mutation is therefore trivially main-thread-only.

## Performance envelope

`demo/test/benchmark.gd` measures the CPU path without rendering. On the development Windows machine (Godot 4.7.2 headless, 100k entities, 512-node pool, 300 m focus orbit, 240 forced ticks):

| Mode | Median tick | p95 tick | Band instances |
|---|---|---|---|
| kinematics only (`--kinematics-only`) | 0.8 ms | 9.3 ms | 0 |
| full tick, band off (`--no-far`) | 4.1 ms | 70.7 ms | 0 |
| full tick, band on | 12.1 ms | 65.1 ms | 6,242 |

Spawning 100k entities takes about 0.15–0.3 s. These are desktop numbers on an old laptop CPU, not mobile ones: 100k is beyond the recommended count for a 60 Hz tick on the target Android hardware. The far band roughly triples the full-tick cost at this scale because the tick scans capacity again to rebuild band membership; disable it or use a smaller `far_visual_radius` when the CPU budget is tight. The hot scans read the compact `state_codes_` mirror instead of the cold slab, which cut the full tick roughly in half. The 10k demo scene reports ~0.5–1.5 ms per tick.

## Known limitations

- **No GECS or OWDB adapters.** The manager is the sole owner of entity state.
- **No prewarm / fast-travel pass.** Activation is limited to the normal per-tick budget.
- **`pool_max_size` counts parked nodes on demand.** Stale `ObjectID`s for externally freed parked nodes are discarded on acquisition; the cap itself is checked only when a pool is empty and growth is allowed.
- **Reserved fields.** `health` is fixed at 100 and `target` is unused.
- **Budget naming.** `spawn_budget_per_frame` is enforced per simulation tick; up to 4 ticks per physics frame means up to 4× the budget in one frame.
