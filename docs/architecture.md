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

`spawn()` looks up the archetype id, then `SimState::spawn()` takes a slot from the free list (growing if empty), writes position and yaw, zeroes velocity, resets health/target, assigns a fresh `spawn_serial`, sets `FROZEN`, and returns the handle. The manager clears any payload stored for the slot.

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
- set to the archetype's baseline `process_mode` and visibility (captured from a fresh scene instance at registration),
- marked `top_level`,
- set to the global transform `Transform3D(baseline_basis.rotated(UP, slot_yaw - baseline_yaw), slot_position)`. This applies the slot position and yaw and resets root pitch/roll/scale to the archetype baseline,
- recorded in `active_by_index_` and in `node_oid`,
- marked `ACTIVE`,
- connected to the `tree_exiting` watchdog,
- passed to `_bubble_lod_restore_state(payload, handle)` if the node defines that hook,
- announced with `entity_activated(index, generation, node)`.

### Deactivation

The deactivation pass iterates a snapshot of `active_by_index_`. A missing `ObjectID` target is treated as external deletion (`mark_unsynced`, drop from the map). Otherwise the entity is kept if `distance_sq <= deactivate_radius²`.

For an entity beyond the exit radius, the manager writes `global_position` and global yaw back into the slot, disconnects the watchdog, runs `_bubble_lod_capture_state(handle)` (if defined) and stores the returned payload, runs `_bubble_lod_reset_state()` (if defined), parks the node back into the archetype pool, sets the slot `FROZEN`, removes it from the active map, and emits `entity_deactivated(index, generation)`. Parking reparents the node under `PoolRoot`, hides it, disables processing, clears `top_level`, and restores the archetype baseline transform. `focus_lost` and freeze-all use the same path.

`despawn()` of an active entity parks the node through the same reset/park path but skips payload capture, clears the slot's payload, and does not emit `entity_deactivated`. Despawning a frozen/unsynced entity only clears its payload and recycles the slot.

The asymmetric comparisons (`<= activate`, `> deactivate`) plus the 150/180 defaults implement the hysteresis band.

## Pooling

Pools are `std::vector<ObjectID>` per archetype. `register_archetype()` validates the scene root with a probe instance, captures the archetype baseline from it (root `Transform3D` and yaw, visibility, `process_mode`, and far-visual layers: relative transforms, meshes/material rules and mesh AABBs), pre-instantiates `pool_size` nodes, and parks each immediately. With `pool_size = 0` the probe is freed after capture. `release_node()` reads the slot's `archetype_id` **before** the slot is recycled and pushes the node's `ObjectID` back onto that archetype's vector. `acquire_node()` resolves each ID through `ObjectDB::get_instance()`, discarding stale entries and skipping nodes queued for deletion — a parked node freed externally cannot become a dangling pointer.

Archetype scenes and their normalized far-proxy configuration are immutable after registration. `register_archetype()` looks up the name first: if it exists with the exact same `PackedScene` resource instance and the same resolved layer -> proxy configuration (or both have no proxies), the call is a no-op (it ignores `pool_size` and does not append nodes or rebuild far visuals); a different/missing proxy configuration or a different scene logs an error and returns without touching the pool, active nodes, payloads, or far visuals. A fresh registration validates the scene and all proxy mappings on the probe instance, and commits the name only after extraction succeeds.

Parked nodes are:

- parented under a manager-owned `Node` child named `PoolRoot` (created lazily),
- hidden (`set_visible(false)`),
- `PROCESS_MODE_DISABLED`,
- not `top_level`,
- reset to the archetype baseline transform.

Activation restores the baseline visibility and `process_mode`.

`PoolRoot` and far-layer `MultiMeshInstance3D` nodes are tracked by `ObjectID`, not cached raw pointers. If either helper node is externally freed, `ensure_pool_root()` or `ensure_far_instances()` creates a replacement on demand and stale parked-node IDs are discarded by `acquire_node()` (T24).

`pool_allow_grow = false` turns an empty pool into a failed activation: `pool_exhausted(archetype)` is emitted at most once per archetype per tick, deduplicated through `exhausted_scratch_`, and the candidate is skipped. With growth enabled there is no hard cap — the manager instantiates as needed. Instantiation failure (null scene, non-`Node3D` root) is also reported as exhaustion.

### World-space active transforms

`BubbleLODManager` extends `Node`, not `Node3D`, so a `Node3D` child would inherit an identity transform and could additionally sit under a transformed ancestor. Active nodes are therefore set `top_level`, making their transforms world-space regardless of where the manager lives in the scene tree.

BubbleLOD owns the slot position and global yaw. Activation builds the root transform from the archetype's baseline basis rotated about world Y by `slot_yaw - baseline_yaw`, placed at the slot position; root pitch/roll/scale come from the archetype baseline, not from the previous entity that used the node. While active, gameplay owns the node's transform; only `global_position` (each physics frame and before save) and global yaw (at deactivation/save) are read back. `active_slot_yaw()` keeps the slot yaw unchanged when the root basis still equals the basis applied at activation (avoiding Euler drift when the baseline has non-uniform scale and pitch/roll); if gameplay changed the root basis, it falls back to `Node3D::get_global_rotation().y`. Per-entity pitch/roll/scale must be restored by `_bubble_lod_restore_state()` and captured by `_bubble_lod_capture_state()` if they need to survive.

## Lifecycle hooks and payloads

The manager keeps a sparse `std::unordered_map<uint32_t, Variant> entity_payloads_`, keyed by slot index and holding only non-nil payloads. The public `set_entity_payload()` / `get_entity_payload()` API validates the generational handle and the data-only contract; `set_entity_payload(handle, null)` erases the entry. `spawn()`, `despawn()`, and `clear_world()` clear entries; `load_world()` replaces the whole map.

Hooks are duck-typed methods on the archetype root script:

- `_bubble_lod_capture_state(handle) -> Variant` runs during `release_node(..., true)` (deactivation, freeze, focus loss) after position/yaw write-back and before the reset hook, and from `sync_active_for_save()` for every active node during `save_world()`. The return value replaces the stored payload; `null` clears it; a non-data result logs an error and clears it. If the method is absent, the stored payload is unchanged.
- `_bubble_lod_reset_state()` runs on every return to the pool, including despawn, and when `clear_world()` parks active nodes during `load_world()`. It runs before the node is hidden/disabled and reset to the baseline transform.
- `_bubble_lod_restore_state(payload, handle)` runs after the node is marked `ACTIVE` and connected to the watchdog, immediately before `entity_activated` is emitted. There is no reset/restore hook on fresh instantiation before first activation; a freshly instantiated node already has scene-default state.

Payloads are restricted to data-only Variants: primitives, strings/paths, math and geometry built-ins, packed arrays, and arrays/dictionaries whose elements (and dictionary keys) are themselves data-only. Objects (`Node`, `Resource`, `RefCounted`, ...), `Callable`, `Signal`, `RID`, and cyclic containers are rejected. Validation is recursive with a 64-level depth limit and a 1,000,000-value total budget. `set_entity_payload()` returns `false` on violation and leaves the existing payload untouched; `load_world()` rejects a record that decodes to `null` or a non-data value as `ERR_FILE_CORRUPT` before commit.

While a hook is running (`hook_call_active_`), re-entrant mutating manager calls are refused with `ERR_PRINT`: `register_archetype()`, `spawn()`, `despawn()`, `set_entity_velocity()`, `set_entity_payload()`, `debug_force_tick()`, `save_world()` (`ERR_BUSY`), and `load_world()` (`ERR_BUSY`). This prevents a hook from recycling the slot or node whose transition is in progress.

`clear_world()` is used by `load_world()` to park current active nodes (with `capture = false`, so reset hooks run but no payload is captured), drop the active/watchdog maps, clear payloads, and reset `SimState`.

## Watchdog

`connect_watchdog()` creates a `Callable` from `_on_node_tree_exiting` bound to the slot index **and generation** and connects it to the node's `tree_exiting` signal with `CONNECT_ONE_SHOT`; the `Callable` is stored in `watchdog_by_index_` so it can be disconnected precisely. The generation check makes a stale connection harmless if the slot was recycled before the signal fired.

If the signal fires without the manager initiating it:

- the slot is marked `UNSYNCED` and its `ObjectID` cleared,
- the entry is erased from `active_by_index_` and `watchdog_by_index_`,
- **no position is written back**, no capture/reset hook runs, and **no `entity_deactivated` is emitted**.

The entity's stored payload (if any) is retained for the unsynced slot and is still saved and delivered to the restore hook when the entity next activates with a node.

Two guards keep teardown safe:

- `shutting_down_` is set in `NOTIFICATION_PREDELETE` and in the destructor, so callbacks during manager destruction are ignored.
- `despawn_in_progress_` is set around the reparent inside `park_node()`, so the `tree_exiting` caused by reparenting does not masquerade as external deletion.

`pull_active_positions()` also re-checks `ObjectDB::get_instance()` each frame as a defensive path for a missed notification.

Active nodes must not be reparented by gameplay: leaving the tree is treated as external deletion, so the entity becomes `UNSYNCED` while the old node stays alive under its new parent. The manager will activate a fresh pooled node for that slot on a later tick.

## Far-visual band

`far_visual_radius` (default 450 m, 0 disables) adds an optional T1 tier. During registration, `collect_far_layers()` walks the fresh probe scene depth-first and gives every visible `MeshInstance3D` with a mesh one `FarLayer` (a hidden mesh or hidden subtree is skipped). Each layer records its canonical `source_path` relative to the archetype root. `register_archetype()` accepts an optional fourth `far_proxies: Dictionary = {}` mapping strict relative `NodePath` keys (resolved against the probe root; `.` for a root mesh) to authored `Mesh` resources; active entities always instantiate the original scene, and missing mappings fall back to the source mesh per layer. Validation rejects non-`NodePath` keys, empty/absolute paths, `..` traversal, subnames, non-`Mesh`/null values, unresolved or hidden/non-mesh/ineligible targets, duplicate aliases resolving to one layer, zero or mismatched source surface counts, and invalid proxy AABBs (non-finite position/size, negative size, or max extent <= 0.0001; zero-thickness planar proxies pass). Any failure aborts registration before committing the name (or mutates nothing on a rejected re-registration). A layer stores:

- the mesh instance's accumulated `Transform3D` relative to the archetype root through intervening `Node3D`s (the root's own baseline transform is excluded because it is applied per entity; if the root itself is the mesh, this relative transform is identity);
- the final target mesh (mapped proxy, or source when unmapped) and its material setup from `prepare_far_mesh()` using the source `MeshInstance3D.get_active_material(i)` values as authoritative per surface, including `null`:
  - if every target surface material already equals the source active material, the target mesh is reused unchanged (source or proxy);
  - if every source surface resolves to the same valid material, the target mesh is reused and the layer node receives that material as `material_override` (hiding any differing embedded proxy materials);
  - if per-surface active materials differ, or all source materials are `null` while the proxy carries embedded materials, the target mesh is duplicated once and active materials are set on the copy, including clearing null slots so proxy embedded materials never appear; authored proxy/source resources are never mutated;
  - `material_overlay`, if present, is copied from the source `MeshInstance3D` to the layer node;
- the final rendered mesh's `get_aabb()` as local bounds.

The first layer is named `FarVisual_<archetype>`, later layers `FarVisual_<archetype>_2`, `_3`, and so on. Each layer lazily creates its own `MultiMesh`/`MultiMeshInstance3D` whose instance capacity grows with the band population; layer instances are `top_level` so transforms are world-space even when the manager is nested. A skinned mesh instance or one with blend shapes logs a warning: the far band uses its static mesh/base shape.

At the end of each tick, `update_far_visuals(focus)` maintains runtime-only far membership and dirty state (not serialized; save format v2 unchanged):

- **Persistent membership and exact dense mapping:** `ArchetypeRuntime::far_indices` persists while membership is valid, and `far_dense_index_[slot]` is the exact dense index in that slot's owning archetype's `far_indices`, or `-1`. Intended invariant: every positive dense entry corresponds to exactly one live FROZEN in-band member in its owning archetype, and every `far_indices[k]` entry satisfies `far_dense_index_[slot] == k` with no duplicates/cross-archetype entries. Structural invalidation marks membership invalid; full rebuilds clear/repopulate it, and debug builds run the limited one-directional `DEV_ASSERT` check described below (not an exhaustive bidirectional proof).
- **Clean fast path:** a tick with no structural invalidation, no layer-node problem and no moving far member skips full-capacity scanning, transform/bounds/population, full-buffer upload, AABB writes and visibility writes entirely. The only far work is the O(archetypes + layers) read-only layer-node validation: stored `ObjectID` resolution, queued-for-deletion check, local `Node3D.is_visible()`, retained MultiMesh/bounds presence and capacity. It does not check `get_parent()`, `is_inside_tree()` or `is_visible_in_tree()`. Disabled/unresolved focus (including non-finite focus vectors) hides visible layers and clears membership on the transition tick. Repeated disabled/no-focus ticks still perform an O(layers) read-only local visibility inspection to detect externally re-shown layers; when all layers are already hidden they perform no full-capacity scan, transform writes, uploads, AABB updates or `set_visible()` writes. Local layer-node `is_visible()` rather than the cached `far_visuals_hidden_` flag is the source of truth, and already-hidden layers receive no repeated `set_visible()` calls. Runtime reset also reconciles layers re-shown by lifecycle reset hooks during clear/load.
- **External far-layer node contract:** freeing or queue-freeing a layer node is detected through the stored `ObjectID`/queued flag. On a subsequent non-empty full rebuild, `ensure_far_instances()` creates a replacement `MultiMeshInstance3D` under the manager; when membership is empty, recreation is deferred until a non-empty rebuild. Directly setting a populated layer's local `visible = false` is detected by the local `is_visible()` check and restored by the next full rebuild; re-showing an empty hidden layer is detected and hidden again. **External reparenting or detaching of a live layer node is unsupported and is not detected or repaired:** there is no parent check, no watchdog on layer nodes and no reattachment step. If the node remains alive, locally visible and not queued for deletion, the fast path may treat it as valid, and a full rebuild updates the same node rather than creating or reparenting a replacement. Hiding via an ancestor/reparented parent is also not detected because the check is local `is_visible()`, not tree visibility. If the node is later freed or queued for deletion, the supported deletion path applies. Arbitrary external changes to retained MultiMesh internals (`set_buffer` contents, `visible_instance_count`, `custom_aabb`) are not detected on clean ticks; a later full rebuild recomputes/overwrites buffer contents, `visible_instance_count` and custom AABB, and an incremental upload affecting that layer also rewrites the full retained CPU buffer (and the guarded custom AABB when retained bounds changed). Replacing a layer node's `multimesh`, mesh or material resources, or changing authored scene/proxy configuration, is not repaired by same-archetype re-registration (an idempotent no-op) or rejected re-registration; use a new archetype name/world or fresh manager. No resync API is added.
- **Debug-only invariant validation (limited scope):** after full rebuilds, debug-enabled builds (`DEBUG_ENABLED`, including `template_debug`/CI debug builds) assert `validate_far_membership_invariant(p_focus)` via `DEV_ASSERT`; `template_release` builds compile the assertion out and do not execute it. `DEV_ASSERT` is the godot-cpp trap macro: on a false condition it reports an error and traps rather than attempting silent recovery. The validator costs O(capacity + far-band members + archetypes). It checks `far_dense_index_` capacity size; counts positive dense entries; and for each listed `far_indices` entry checks slot bounds, FROZEN state, owning-archetype metadata, exact unique dense-index back-reference, shared finite in-band membership, and that listed member count equals positive dense-entry count. It is one-directional: it does not scan all FROZEN capacity slots to prove every in-band slot is present, and it runs only after full rebuilds, not after incremental dirty updates. It does not inspect uploaded buffers, counters, layer transforms/meshes/materials, custom AABBs or visibility. Passing it is a debug structural backstop, not proof of incremental correctness; incremental behavior rests on source-level reasoning plus runtime T26/T28 and dirty/motion parity coverage. Separately, `validate_moving_slot_invariant()` is debug-asserted after moving-list compaction/prune/reset changes and checks vector/inverse-index consistency, FROZEN state, non-zero velocity and positive-index count conservation.
- **Membership-stable incremental updates:** the manager tracks FROZEN slots with non-zero velocity via runtime-only moving flags/list updated by every state/velocity mutation path. After integration, only moving slots are inspected for band entry/exit and dirty far membership. If membership is unchanged, each dirty far member's root transform is computed once and applied to every affected layer's dense buffer slot; conservative bounds are expanded only for dirty entries. Every affected layer still calls `set_buffer()` with its full packed capacity buffer (the public MultiMesh/RenderingServer API has no partial range update), so sparse movement reduces transform/bounds/populate work but not per-dirty-layer full-buffer uploads. Clean ticks perform zero uploads. A defensive incremental preflight validates dense ownership/state/archetype and layer availability before mutating any buffer, bounds or profiling counter; any mismatch invalidates far state and falls through to the full rebuild in the same update call with no partial writes or duplicate uploads. Under the single-threaded public API and maintained invariants those preflight failures are defensive-only (structural layer faults are already caught before the scan, and every state/slot mutation invalidates full state or refreshes tracking); the fall-through protects future internal paths.
- **Full rebuild fallback:** first update, focus change/loss/restoration (including player-path focus), far/activate radius setters, spawn/despawn, activation/deactivation/unsynced transitions, moving slots entering/leaving the band, new archetype registration (not idempotent same-config re-registration), load/clear world, external layer-node deletion/recreation (not reparenting/detaching), invalid dense/capacity/layer state, and the bounded-bounds refresh all take the existing full collect/transform/bounds/upload path. Supported invalidation mechanisms are therefore focus/radius changes, structural entity or archetype mutations, load_world/clear, membership boundary crossings, external layer-node deletion/hiding, and the bounded-bounds policy; there is no separate public force-resync method. All position/yaw/state mutation paths are audited: frozen integration is tracked by velocity (post-integration velocity changes defer moving-slot retirement until the tick's far update consumes the moved slot); active-node movement/teleports/restore hooks/signals are captured on deactivation write-back, save/load replaces state, and every manager mutation invalidates centrally. Non-finite focus is treated as unresolvable; non-finite FROZEN positions or slot yaws are excluded from membership by the shared positive finite predicate in full rebuilds, incremental scans and debug invariant validation; non-finite positions are never activated, and a non-finite active position deactivates on the next tick. This prevents NaN predicate disagreement and permanent full-rebuild loops while keeping output buffers finite.
- **Conservative bounded bounds:** full rebuilds compute the exact transformed-AABB union per layer and store it with the exact diagonal. Dirty updates only expand retained bounds with the new transformed AABB (never shrink), upload a 0.01-guarded copy when changed, and trigger an exact full-rebuild bounds recompute on the next tick after 600 dirty updates or when the conservative diagonal exceeds 2x the last exact diagonal, preventing indefinite growth while preserving culling correctness.
- **Non-finite input handling (intentional defensive behavior):** a resolved non-finite focus (non-finite player global position or debug focus; a resolved non-finite player focus returns unresolvable without falling back to debug focus) is treated as unresolvable: transitions are skipped and far visuals are hidden; repeated no-focus ticks perform only the O(layers) local visibility inspection described above. Frozen integration still runs before focus resolution. A later finite resolvable focus invalidates/reconciles and rebuilds finite members. The shared `far_band_contains()` predicate requires finite slot yaw, finite squared distance and `activate_sq < dist_sq <= far_sq`; non-finite FROZEN positions are excluded from far membership and the activation scan never activates a slot with non-finite distance. A non-finite yaw alone excludes a slot from far membership, but it is not checked by the activation scan (which tests source position distance only). An ACTIVE slot with a non-finite position fails the finite within-deactivate-radius keep condition and deactivates on its next tick with a resolvable focus. A non-finite velocity is treated as non-zero by `v != 0.0f`, so the slot remains in the moving-slot list and incurs moving-list scan bookkeeping; its integrated position becomes non-finite, the predicate excludes it from membership, and it produces no far transform/upload/AABB work. T28 covers NaN positions/yaw/velocity/focus and finite-focus recovery; source uses `std::isfinite` and comparisons that also cover +/-Infinity, but +/-Infinity is not separately exercised by the retained tests. This is defensive handling of reachable non-finite inputs, not a claim that all non-finite entity/transform state is sanitized or repaired.
- **Transforms/material rules:** for every entity/layer the written transform is
```text
root_basis      = baseline_basis.rotated(UP, slot_rot_y - baseline_yaw)
instance_basis  = root_basis * layer.transform.basis
instance_origin = slot_position + root_basis.xform(layer.transform.origin)
```
which matches the active `MeshInstance3D.global_transform`. Proxies/materials/overlays are unchanged; `visible_instance_count` hides capacity tail; capacities double on full rebuild growth only. `debug_stats()["far_visual"]` counts band entities once per entity, not per layer.

Far instances disable shadows and GI. The far band reflects the authored baseline scene: runtime child transforms, child visibility, animation, particles/CSG, skinned deformation and blend shapes are not mirrored; non-`MeshInstance3D` visuals are not represented.

## Tick loop

`_physics_process(delta)`:

1. Return immediately if `shutting_down_`.
2. Return if `simulate_when_paused` is `false` and the SceneTree is paused or `Engine.time_scale == 0`.
3. `pull_active_positions()` — active node transforms are authoritative.
4. `accumulator_ += delta`; while `accumulator_ >= 1 / sim_tick_hz` and fewer than **4** steps have run, subtract one period and call `run_tick(period)`.
5. If `accumulator_ > 4 * period`, reset it to 0 to avoid a spiral of death after a stall.

The tick delta is always the exact period, not the frame delta, so simulation time is quantized to the tick rate. `sim_tick_hz` is re-clamped to `>= 1` here as well as in the setter.

`run_tick()` also tracks whether the configured `player_path` was ever resolvable. If it was valid and then disappears, the tick advances far-field kinematics, parks every active node, freezes those slots, emits `entity_deactivated` for each, then emits `focus_lost` and returns without running the activation pass. A path that has never resolved only skips transitions (it does not emit the signal on startup).

## Stage profiling

`set_profiling_enabled(true)` enables optional stage timing/counters for the latest `run_tick()` invocation; it is disabled by default and clears all recorded values on either transition. Normal ticks execute no profiling clock calls and keep the production single-pass loops (clean skip, incremental or full rebuild). The enabled path uses profiling-only 256-entity chunked transform/populate/bounds loops and a profiling-only archetype-resolution cache pass for full rebuilds. `get_stage_profile()` remains a zero-argument script-visible method returning a `Dictionary`: the original 13 fields (`total_ms`, `integration_ms`, `activation_scan_ms`, `activation_sort_ms`, `node_acquire_ms`, `activation_ms`, `deactivation_ms`, `far_collect_ms`, `far_transform_bounds_ms`, `far_upload_ms`, `far_layers`, `far_entities`, `enabled`) remain present, and Phase 2B-3 adds 24 additive keys (12 detailed far-band timing fields and 12 counters), for 37 keys total. This is an additive, script-visible data/API surface change; callers that enumerate every Dictionary key will see the additions. No new public method, property or signal was added in Phase 2B-3.

- `integration_ms`: frozen-position integration loop (C++ or hybrid Rust call).
- `activation_scan_ms`, `activation_sort_ms`, `node_acquire_ms`, `activation_ms`, `deactivation_ms` cover the activation/deactivation lifecycle stages as before.
- `far_collect_ms` (aggregate): full rebuild reset + archetype resolution + slot collection, or incremental moving-list dirty/membership scan; 0 on a clean tick. Detailed full-rebuild leaves: `far_reset_ms`, `far_archetype_resolve_ms`, `far_slot_collect_ms`. Clean/incremental ticks report `slots_scanned=0`; incremental reports inspected moving slots in `frozen_slots_scanned`.
- `far_transform_bounds_ms` (aggregate): `far_transform_ms` (basis/origin calculation, including incremental root caching/per-layer math) + `far_buffer_populate_ms` (12-float transform writes) + `far_bounds_ms` (exact full union or incremental conservative expansion).
- `far_upload_ms` (aggregate): `far_layer_prepare_ms` is tracked separately on full rebuild; the aggregate covers `far_buffer_grow_ms` (resize + `set_instance_count`), `far_visible_count_ms` (`set_visible_instance_count`), `far_buffer_upload_ms` (`set_buffer`, always the full layer buffer), `far_aabb_update_ms` (`set_custom_aabb`), and timed visibility (`far_visibility_ms` also covers hide calls).
- Work counters: `slots_scanned`, `frozen_slots_scanned`, `far_entities` (current far-band entity count, matching `debug_stats`), `dirty_entities` (actual entities updated: 0 clean, dirty far members incremental, all far members full rebuild), `far_layers` (updated layers, 0 clean), `far_layers_total`, `transforms_written`, `multi_mesh_uploads`, `aabb_updates`, `buffer_reallocations`, `buffer_capacity`, `buffer_upload_bytes`, `visibility_writes`, and `visibility_changes`. `set_far_layer_visibility()` skips calls when a layer is already in the requested state, so `visibility_writes` counts only effective `set_visible()` calls that changed state and currently equals `visibility_changes`.
- `total_ms` is whole-tick wall time (the same tick duration stored in `sim_ms_last_tick_`). Focus resolution, `pull_active_positions()` (outside the tick) and small bookkeeping are not assigned to a stage. Aggregate fields are sums of detailed leaf fields when profiling is enabled and include split-instrumentation overhead; detailed timings are diagnostic comparisons, not production frame timings.

Timing uses `std::chrono::steady_clock`; clock calls happen only inside enabled branches and are never per-entity in the disabled path. Profiling is main-thread diagnostic instrumentation, not GPU timing.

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

`save_world()` / `load_world()` use a single little-endian blob produced by `SimState::serialize()` (format version 2):

```text
u32 magic "HYSM" | u32 version (= 2) | u64 payload_size | u64 FNV-1a payload checksum
u32 capacity | u32 alive_count | u64 next_spawn_serial
u32 archetype_count | (u32 utf8_len, bytes)*
u32 slot_count (= capacity)
  per slot: u64 generation | u64 spawn_serial | u32 archetype_id | u32 target
            u16 health | u8 state | f32 rot_y | 3x f32 position | 3x f32 velocity
u32 free_count | u32 free_index*
u32 payload_count
  per payload: u32 slot_index | u32 byte_len | byte_len bytes
```

The payload tail is version 2 only. `payload_count` is followed by that many records (`save_world()` emits them sorted by `slot_index`), each belonging to a distinct live (non-free) slot; each `bytes` blob is Godot's binary Variant encoding (`var_to_bytes()`) of a data-only payload. A save with no payloads ends with `u32 0` (four zero bytes). Version 1 snapshots have no tail and remain readable: `SimState::deserialize()` accepts versions `1..2`, and a version 1 load yields an empty payload map.

The header and payload are validated in full before anything is committed. Checks run on magic/version, payload size, checksum, slot count, generation range, state codes, archetype ids, `alive_count`, and the free-list set. A claimed capacity must also fit its minimum 55-byte slots in the remaining payload, so a tiny crafted file cannot trigger large allocations. For version 2, the payload tail is checked for: `payload_count <= capacity`, in-range non-free slot indices, no duplicate slot records, each byte length fitting the remaining bytes, and no trailing bytes. `BubbleLODManager::load_world()` then decodes every payload record with `bytes_to_var()` before commit and rejects `null` or any non-data Variant (including an encoded Object placeholder or cyclic/over-deep container) as `ERR_FILE_CORRUPT`. A corrupt snapshot returns `ERR_FILE_CORRUPT` and leaves the running world untouched; an unknown magic/version returns `ERR_FILE_UNRECOGNIZED`. T19 fuzzes the parser with truncations, bit flips, byte overwrites, and a crafted capacity bomb; T21 adds version 2 payload round trips plus corrupt NIL, object-encoded, and duplicate-slot payload records; T21b verifies version 1 compatibility.

ACTIVE slots are serialized as FROZEN after active node transforms and payloads are captured: `save_world()` calls `sync_active_for_save()`, which runs `_bubble_lod_capture_state()` on every active node and writes back its `global_position` and global yaw, then collects the data-only payload map (sorted by slot index) and encodes each entry with `var_to_bytes()`. Nodes are never part of a save, and save -> load -> save is byte-identical when active-node captures and payloads are unchanged. On load, `clear_world()` parks existing active nodes into their old archetype pools (running reset hooks), the loaded `SimState` is moved in, runtime archetype ids are remapped by name, and the loaded payload map replaces the old one. All loaded entities therefore start in the frozen/unsynced tiers and re-activate through the normal bubble logic, receiving their payload in the restore hook.

`save_world()` writes a sibling `<path>.tmp`, flushes and closes it, then renames it over the target. A crash or full disk leaves the previous save intact; `DirAccess::rename_absolute` provides atomic replacement on the same filesystem (not guaranteed durability across power loss). `save_world()` / `load_world()` called from inside a state hook return `ERR_BUSY`.

There is no separate per-payload size cap. The whole file, including the payload tail, shares the existing 512 MiB `load_world()` limit; `load_world()` rejects a snapshot larger than that as `ERR_FILE_CORRUPT`.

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
- **Immutable archetypes.** An archetype name is bound to the `PackedScene` resource first registered; replacing it is refused. Register a new name for a different scene.
- **Game-owned state needs hooks.** Pooled-node reuse resets the root transform (to baseline plus slot position/yaw), visibility, and process mode; script fields, child nodes, animation, and physics state must be reset/restored/captured through the lifecycle hooks and data-only payloads.
- **Payloads are data-only and share the save-size cap.** Entity payloads cannot contain Objects, Callables, Signals, RIDs, or cyclic containers, and the entire snapshot (including payloads) must stay under the 512 MiB `load_world()` limit; there is no separate per-payload limit.
- **Far visuals are static meshes and optional authored proxies.** Every visible static `MeshInstance3D` under the archetype root becomes one MultiMesh layer (hidden meshes are skipped). An optional `far_proxies` map can replace each far layer with an authored Mesh (in the source mesh's local space) matching the source surface count; proxies are not generated or simplified automatically, active nodes still use the source scene, and unmapped layers fall back to source. Skinned/animated deformation, blend shapes, particles/CSG and other non-mesh visuals are not represented, runtime child changes are not mirrored, and far instances cast no shadows or GI.
