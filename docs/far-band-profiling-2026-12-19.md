# Phase 2B-3 far-band profiling and dirty-tracking design (2026-12-19)

> **Historical baseline/design report (kept as written at design review time).** The Phase 2B-3 implementation, correctness verification, profiling rerun and rendered benchmarks are recorded in [`far-band-dirty-tracking-2026-12-19.md`](far-band-dirty-tracking-2026-12-19.md), with raw evidence in [`evidence/2026-12-19-far-band-dirty/`](evidence/2026-12-19-far-band-dirty/profile-summary.md). The "not implemented" status statements below describe the earlier design-review snapshot only; the profiling baseline commands/evidence remain the historical Phase 2B-2 baseline. Implementation note: the Phase 2B-3 `get_stage_profile()` keeps its method signature and original 13 keys but adds 24 additive Dictionary keys (12 detailed timings and 12 counters), an additive script-visible data/API surface change; statements below about preserving "public API" should be read with that additive change in mind.


Status: **At the time of this profiling/design audit, Phase 0-3 was complete and work had stopped for design review. Dirty-tracking and upload optimizations had not yet been implemented; those were addressed in the subsequent Phase 2B-3 work documented separately.**

- Baseline repository HEAD at audit start: `c8aa0826827a6fdc396fd67de6fca91bcdcbdb8b` (`main`, matching `origin/main`; no commits after the Phase 2B-2 docs commit).
- Profiling-only commit: `88e82972cd4ef80f102383f7ead28c7948673da9` (initially local; now included in the pushed branch at `d4bb819`; adds opt-in stage instrumentation, T26 assertions and the profiling harness; no production behavior change when profiling is disabled).
- Raw profiling evidence: [`docs/evidence/2026-12-19-far-band-profiling/`](evidence/2026-12-19-far-band-profiling/profiling-summary.md).

Claim labels used below: **VERIFIED** = read from current source or executed locally; **INFERRED** = conclusion from implementation/profiling patterns; **UNVERIFIED** = needs runtime/hardware/follow-up evidence.

## 1. Fresh repository audit and implementation map

### Repository and CI state

- **VERIFIED:** `git fetch origin` showed local `main` and `origin/main` both at `c8aa082`; initial `git status` was clean for tracked files. `git diff c8aa082..HEAD` was empty after fetch; no unreviewed source changes existed since Phase 2B-2.
- **VERIFIED:** Current source at audit start passed the headless suite (`TESTS PASS (0 failures)`, 205 checks, Godot 4.7.2). After the profiling-only commit, `TESTS PASS (0 failures)` with 208 checks (two new T26 checks: detailed counters + disabled/enabled equivalence; one multi-chunk/capacity check).
- **VERIFIED:** GitHub Actions runs `50449613093` (implementation `5d34d0c`) and `50457432495` (final docs `c8aa082`) are both `completed/success`, 14/14 jobs each. The newly added profiling commit is local and has not been pushed or CI-tested yet.

### Tick / far-visual call chain

**VERIFIED from `src/bubble_lod_manager.cpp`:**

```text
_physics_process(delta)
  -> pull_active_positions()                      // active node global_position -> sim position
  -> run_tick(period) [up to 4 fixed ticks per physics frame]
       -> frozen integration loop (C++ or Rust sim_tick)
       -> optional focus_lost -> freeze_all_active + hide_far_visuals + return
       -> resolve_focus(); if unresolved -> hide_far_visuals + return
       -> deactivate pass: ACTIVE -> FROZEN, write back position/yaw, release_node
       -> activate pass: full-capacity scan + nearest-first sort + budgeted acquire/activate
       -> update_far_visuals(focus)
            -> if far_visual_radius <= 0 or <= activate_radius: hide_far_visuals(); return
            -> clear each ArchetypeRuntime::far_indices
            -> full-capacity scan over sim_.capacity():
                 if state == FROZEN:
                   archetypes_.find(meta.archetype_id)  // per-slot hash lookup
                   if archetype has far_layers and activate_radius < dist <= far_visual_radius:
                     far_indices.push_back(slot)
            -> for each archetype:
                 if far_indices empty: hide every layer instance; continue
                 ensure_far_instances()                 // ObjectID validation/recreation
                 count = far_indices.size()
                 for each FarLayer:
                   capacity < count -> buffer.resize(new_capacity*12), set_instance_count(new_capacity)
                   set_visible_instance_count(count)
                   for each far slot: compute root basis/yaw + layer basis/origin,
                       write 12 floats into buffer, expand conservative world AABB
                   set_buffer(layer.buffer)              // FULL capacity*12 float buffer
                   set_custom_aabb(bounds.grow_by(0.01))
                   instance.set_visible(true)
```

**VERIFIED from source and tests:**

- `SimState` stores `pos3_`, `vel3_`, `state_codes_`, `cold_` (`ColdMeta` includes `archetype_id`, `rot_y`, `node_oid`, generation/spawn serial). `spawn()` starts a slot FROZEN with zero velocity. `set_entity_velocity()` writes only the velocity plane; frozen integration applies `pos += vel * delta` for every FROZEN slot. Active nodes remain authoritative for position; deactivation writes position and yaw back and sets FROZEN.
- Control vertices for far membership are `STATE_FROZEN`, `activate_radius < distance <= far_visual_radius`, and `archetype.far_layers` nonempty. Active and unsynced slots are excluded. `debug_stats()["far_visual"]` sums `far_indices.size()` across archetypes.
- `FarLayer` persists `transform`, final `mesh`, `local_bounds`, material override/overlay, `multimesh` Ref, `instance_id`, `buffer` (`PackedFloat32Array`), `capacity`, `source_path` and `proxy_mesh`. `ArchetypeRuntime::far_layers` and `far_indices` are runtime-only (not serialized).
- `ensure_far_instances()` lazily creates `MultiMesh`/`MultiMeshInstance3D` (transform format 3D, mesh, instance count 0, top-level, shadows/GI off, materials, hidden initially) and validates existing layer nodes by `ObjectID` + `is_queued_for_deletion()`. Existing layer deletion is rebuilt; T27 covers deletion of a proxied far layer.
- Capacity growth doubles from 1 until `>= count`, resizes `buffer` to `capacity * 12` floats, and calls `set_instance_count(capacity)`; capacity never shrinks. `buffer` contains hidden tail capacity after the first growth and the whole array is passed to `set_buffer()` every active tick. Buffer layout is three 3-float basis rows each followed by the matching origin component.
- There is no dirty tracking, change detection, focus-history comparison, cached transform, membership map, or "already hidden/visible" tracking. `update_far_visuals()` performs the full collect/transform/bounds/upload path every tick whenever far visuals are enabled and a focus resolves; empty archetypes call `set_visible(false)` on every layer every tick; `hide_far_visuals()` clears `far_indices` and hides every layer every call. `set_far_visual_radius <= activate_radius` hides immediately; other radius/focus changes are only reflected on the next tick.
- Source/proxy semantics are preserved in this review: proxies are immutable registration-time per-layer meshes, active nodes always use the source scene, material authority includes null clearing on a private copy, overlays are copied, local bounds are from the final rendered mesh, and save format remains v2. T27 covers proxy validation/idempotence/null materials/bounds/load behavior; `far_proxy_parity.gd` covers windowed active-reference parity.
- **VERIFIED (hybrid coupling):** frozen integration is called through `BUBBLE_LOD_CALL_RUST` / `sim_tick(pos, vel, state, count, dt)` under `simulation_profile=hybrid`; the signature updates positions only and returns no dirty/moved information. Any design that infers movement from the Rust return value would require an FFI change; a manager-level moving-slot tracker avoids that.

### Existing profiler map (baseline before commit `88e8297`)

- **VERIFIED:** `set_profiling_enabled()` toggles `profiling_enabled_` and clears fields; `run_tick()` resets the profile and only takes stage clocks inside `if (profiling)` at tick/stage boundaries. Existing fields were `total_ms`, `integration_ms`, `activation_scan_ms`, `activation_sort_ms`, `node_acquire_ms`, `activation_ms`, `deactivation_ms`, `far_collect_ms`, `far_transform_bounds_ms`, `far_upload_ms`, `far_layers`, `far_entities`, `enabled`.
- Existing far profiling collapsed reset+resolution+collection into `far_collect_ms`, transform+populate+bounds into `far_transform_bounds_ms`, and capacity setup+upload+AABB+visibility into `far_upload_ms`, with no counters for slots scanned, transforms written, uploads/bytes, AABB updates, capacity/reallocations or visibility changes. `ensure_far_instances()` and layer lookup were untimed.
- **VERIFIED (commit `88e8297`):** the opt-in profiler now separates `far_reset_ms`, `far_archetype_resolve_ms`, `far_slot_collect_ms`, `far_layer_prepare_ms`, `far_transform_ms`, `far_buffer_populate_ms`, `far_bounds_ms`, `far_buffer_grow_ms`, `far_visible_count_ms`, `far_buffer_upload_ms`, `far_aabb_update_ms`, `far_visibility_ms`, plus counters `slots_scanned`, `frozen_slots_scanned`, `dirty_entities`, `far_layers_total`, `transforms_written`, `multi_mesh_uploads`, `aabb_updates`, `buffer_reallocations`, `buffer_capacity`, `buffer_upload_bytes`, `visibility_writes`, `visibility_changes`. The disabled path keeps the original loops and has no profiling clock calls; profiling-enabled collection uses a profiling-only archetype-resolution cache pass and 256-entity chunked transform/populate/bounds loops. Existing aggregate fields remain as sums of the detailed leaves.
- **VERIFIED:** `demo/test/profile_far_band.gd` (new) runs a deterministic frozen-far static scenario (all entities in the far band, fixed focus, zero velocity, same field/seed and proxy benchmark maps as the rendered benchmark), captures the setup tick separately, measures 120 steady ticks with profiling, then measures 120 normal-path control ticks with profiling disabled. T26 now asserts detailed counters, disabled/enabled far output equivalence, and multi-chunk/capacity padding (`300` entities in a `512` capacity buffer).

### Current bottleneck assessment

| Area | Observation from profiling | Assessment |
|---|---|---|
| Full-capacity scans | `slots_scanned` equals capacity (`16384/32768/65536` at 10k/25k/50k), exceeding frozen count (`10000/25000/50000`) by free-tail slots; `far_collect_ms` is 0.25/0.64/1.23 ms at 10k/25k/50k. Archetype resolution is ~0.138/0.344/0.643 ms and slot collection ~0.111/0.289/0.583 ms. | Real but secondary to transform work (~10% at 50k single, ~5.6% of profiled total at 50k multi). Per-tick clearing/rescanning is avoidable on unchanged frames. |
| Archetype/layer resolution | Per-frozen-slot `archetypes_.find(meta.archetype_id)` is done every collection; layer instance lookup/ensure is tiny (`far_layer_prepare_ms` <= 0.008 ms). | Hash lookup is part of collection; avoid via persistent membership/dirty sets for clean/static ticks, or cache for incremental motion. |
| Transform calculation | `far_transform_ms` dominates: 50k single 6.641 ms (55.9% of profiled total), 50k multi 13.547 ms (61.6%). Multi is almost exactly 2x single at the same entity count, consistent with the code recomputing `root_basis = baseline.rotated(yaw)` inside each layer loop. | Primary target. Skip clean entities; compute a moved entity's root transform once and reuse across layers in incremental updates. Full-rebuild path fallback can remain unchanged initially. |
| Bounds | `far_bounds_ms`: 50k single 1.776 ms (14.9%), multi 3.562 ms (16.2%), recomputed for every entity every tick. | Secondary target. Incremental dirty updates can expand a retained conservative layer AABB; full rebuild recomputes exact union. |
| Buffer population | `far_buffer_populate_ms`: 0.467 ms single, 0.945 ms multi at 50k. | Small; write only dirty 12-float entries in incremental path. |
| Buffer allocation/growth | Steady ticks have 0 reallocations after warm-up; setup tick has 1 reallocation per layer (2 for multi). Capacity is power-of-two padded: 10k -> 16,384; 25k -> 32,768; 50k -> 65,536 (per layer). Windowed setup allocation is expensive (multi 50k setup grow ~16.0 ms, first upload ~11.6 ms) but one-time. | Do not change growth strategy in Phase 2B-3; keep setup warm-up separate. |
| MultiMesh upload | Steady `far_buffer_upload_ms` (one `set_buffer` per layer per tick): 50k single 0.765 ms headless / 0.840 ms windowed; multi 1.572 / 1.679 ms. Upload bytes per tick are capacity-driven: 50k single 3,145,728 B, multi 6,291,456 B; 10k single 786,432 B. Hidden tail capacity is uploaded because the whole buffer is passed. | Upload is ~6-8% of profiled total at 50k, not the dominant cost, but it is 100% avoidable on clean frames and unavoidable as a whole-buffer call on dirty frames unless per-instance updates prove worthwhile. |
| AABB / visible count / visibility calls | Steady AABB updates 1 single or 2 multi per tick; visibility writes 1/2 per tick with 0 actual visibility changes; visible-count calls 1/2 per tick; all timings are tiny (<0.02 ms combined) but calls are unconditional. | Skip when clean; keep correctness checks for external layer deletion/visibility. |

**INFERRED:** for unchanged/no-op static frames, the far path is doing ~92-96% of the profiled tick work (far leaf-stage sum ~10.90/11.88 ms single, ~20.89/21.97 ms multi headless; ~93-96% windowed) with identical inputs and outputs every tick. A clean-frame fast path can eliminate essentially all of that work without changing layout, existing keys, or public method signatures (the subsequent implementation adds additive `get_stage_profile()` Dictionary keys; see the Phase 2B-3 report). For moving frames, transform+bounds+populate dominate (~75-82% of profiled work), so incremental dirty-entity updates plus per-archetype transform reuse are worthwhile; full-buffer `set_buffer` remains a smaller fixed cost.

## 2. Profiling results (Phase 1)

### Method and environment

- **Hardware/OS:** Windows 10 19045, AMD A9-9420 Radeon R5 (2 cores/2 logical), Godot 4.7.2-stable console, MinGW-w64 GCC 16.2.0 `template_debug` single precision cpp build, SCons 4.11.1.
- **Harness:** `demo/test/profile_far_band.gd`, scenario `frozen_far_static` (all entities far, fixed focus, zero velocity; proxy benchmark geometry, field [-500,500], seed `0xB0BB1E`, far radius 2000). One setup tick captured separately; then 120 steady ticks with profiling enabled; then 120 steady control ticks with profiling disabled. Three independent processes per backend (headless, and windowed Forward+ 1280x720 with Dummy audio; script runs all cases during its first process frame, no camera/rendering workload beyond live RenderingServer storage).
- **Caveat:** profiling-enabled collection uses split resolution/chunked loops and leaf timers; its total is ~16-17% higher than the disabled control tick (for example 50k single headless 10.247 ms disabled vs 11.884 ms profiled; 50k multi 18.846 vs 21.974 ms). Stage times are diagnostic proportions, not production frame times. The disabled control column is the actual normal-path cost. Headless is the primary stage breakdown; windowed confirms the same relative profile plus heavier one-time setup allocation. Windowed 50k multi disabled-control p95 had a reproducible ~67 ms tail outlier despite median 18.79 ms; treat that tail as environment/renderer noise and do not use it as reliable evidence.

### Headless steady-state median per run (ms), profiling enabled unless noted

| Arch | Count | Disabled tick (normal path) | Profiled total | Far collect total | Reset | Archetype resolve | Slot collect | Layer prepare | Transform | Buffer populate | Bounds | Buffer upload | Far upload total |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10000 | 2.007 | 2.393 | 0.252 | 0.000 | 0.138 | 0.111 | 0.002 | 1.316 | 0.097 | 0.353 | 0.189 | 0.198 |
| single | 25000 | 4.972 | 5.857 | 0.641 | 0.000 | 0.348 | 0.291 | 0.004 | 3.306 | 0.231 | 0.888 | 0.351 | 0.365 |
| single | 50000 | 10.247 | 11.884 | 1.227 | 0.000 | 0.644 | 0.583 | 0.005 | 6.641 | 0.467 | 1.776 | 0.765 | 0.779 |
| multi | 10000 | 3.752 | 4.424 | 0.252 | 0.000 | 0.140 | 0.111 | 0.005 | 2.676 | 0.198 | 0.709 | 0.374 | 0.387 |
| multi | 25000 | 9.263 | 10.851 | 0.638 | 0.000 | 0.344 | 0.289 | 0.007 | 6.747 | 0.468 | 1.775 | 0.716 | 0.736 |
| multi | 50000 | 18.846 | 21.974 | 1.233 | 0.000 | 0.643 | 0.583 | 0.008 | 13.547 | 0.945 | 3.562 | 1.572 | 1.594 |

Windowed Forward+ steady medians track headless closely (e.g. 50k single disabled 10.089 ms, profiled total 11.785 ms, transform 6.642, bounds 1.772, buffer upload 0.840; 50k multi disabled 18.790 ms, profiled total 21.891 ms, transform 13.525, bounds 3.558, buffer upload 1.679). Full windowed and headless tables, per-trial ranges and setup-tick timings are in [`profiling-summary.md`](evidence/2026-12-19-far-band-profiling/profiling-summary.md) and [`profiling-summary.json`](evidence/2026-12-19-far-band-profiling/profiling-summary.json).

### Work counters (same per steady tick; 3 processes identical)

| Arch | Count | Slots scanned | Frozen slots scanned | Far entities | Dirty entities (baseline = all far) | Layers | Transforms written | MultiMesh uploads | AABB updates | Buffer capacity | Reallocations steady/setup | Upload bytes/tick | Visibility writes steady/setup | Visibility changes steady/setup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10000 | 16,384 | 10,000 | 10,000 | 10,000 | 1 | 10,000 | 1 | 1 | 16,384 | 0/1 | 786,432 | 1/2 | 0/2 |
| single | 25000 | 32,768 | 25,000 | 25,000 | 25,000 | 1 | 25,000 | 1 | 1 | 32,768 | 0/1 | 1,572,864 | 1/2 | 0/2 |
| single | 50000 | 65,536 | 50,000 | 50,000 | 50,000 | 1 | 50,000 | 1 | 1 | 65,536 | 0/1 | 3,145,728 | 1/2 | 0/2 |
| multi | 10000 | 16,384 | 10,000 | 10,000 | 10,000 | 2 | 20,000 | 2 | 2 | 32,768 | 0/2 | 1,572,864 | 2/4 | 0/4 |
| multi | 25000 | 32,768 | 25,000 | 25,000 | 25,000 | 2 | 50,000 | 2 | 2 | 65,536 | 0/2 | 3,145,728 | 2/4 | 0/4 |
| multi | 50000 | 65,536 | 50,000 | 50,000 | 50,000 | 2 | 100,000 | 2 | 2 | 131,072 | 0/2 | 6,291,456 | 2/4 | 0/4 |

**Profiling conclusions:**

- **VERIFIED by execution:** unchanged ticks still scan the full capacity, resolve every frozen slot, rewrite every transform/bound, upload the full padded buffer for every visible layer and call AABB/visibility/visible-count APIs. Steady reallocations are zero; all buffer capacity is retained from the setup tick (1 reallocation per layer) and hidden padding is included in every upload.
- **VERIFIED by execution:** multi-layer cost is approximately double single-layer for transform/bounds/upload/populate at the same entity count: 50k multi has 100,000 transforms written across 2 layers and 6,291,456 uploaded bytes/tick vs 50,000 transforms and 3,145,728 bytes/tick for single. Collection and layer-prep are nearly identical between single/multi.
- **VERIFIED by execution:** the node/API visibility and AABB calls are cheap per-tick (<0.02 ms) but unconditional on unchanged ticks; the dominant avoidable work on unchanged frames is transform+bounds+populate (+ upload).
- **INFERRED:** setup allocation/reallocation and first upload are one-time costs and should stay outside steady measurements/benchmarks (warm-up already builds capacity; this was confirmed by setup vs steady gold values).
- **UNVERIFIED:** GPU-side cost/behavior of `set_instance_transform` versus full `set_buffer` on target hardware; current probe is exploratory API/behavior verification only (see below). No 100k proxy profiling was attempted.

### Godot MultiMesh partial-update API check (Phase 2 requirement 7)

**VERIFIED by local API headers and a windowed Forward+ 4.7.2 runtime probe** (`mm-api-probe-forward-plus.txt` in the evidence directory):

- `godot-cpp` `MultiMesh` exposes full-buffer `set_buffer(PackedFloat32Array)` / `get_buffer()` and per-instance `set_instance_transform(index, Transform3D)` / `get_instance_transform(index)`, plus `set_visible_instance_count`, `set_instance_count`, and `set_custom_aabb`. `RenderingServer` exposes the same shape: `multimesh_set_buffer`/`multimesh_get_buffer` and `multimesh_instance_set_transform`/`multimesh_instance_get_transform`, with no partial range/buffer-subrange update method.
- Probe method lists (runtime ClassDB): `MultiMesh` has `set_buffer`, `set_buffer_interpolated`, `get_buffer`, `set_instance_transform`, `get_instance_transform`, `set_visible_instance_count` and related methods; `RenderingServer` has `multimesh_set_buffer`, `multimesh_set_buffer_interpolated`, `multimesh_instance_set_transform`, `multimesh_get_buffer` etc. **No API takes a start/count slice or partial transform range.** `set_buffer_interpolated` is also a whole-buffer call and is not in the project's conservative godot-cpp header/API surface (not used here).
- Runtime behavior verified on N=50,000 instances in Forward+:
  - `set_buffer` copies/replaces the whole 50,000 x 12 float buffer; warm runs took roughly 3.5-4.3 ms in the GDScript probe; `get_buffer()` returns all 600,000 floats (~14.8 ms readback).
  - `set_instance_transform(7, translation(11,22,33))` updated index 7 while indices 0 and 8 retained their prior values; `get_buffer()` reflected only the changed entry. Calling `set_instance_transform` for all 50,000 instances took ~13.0 ms in the probe vs a single bulk `set_buffer` (~3.6 ms). This is an exploratory GDScript measurement, not a C++ production benchmark, but it confirms per-instance setters are a different, slower call pattern for large dirty sets and that there is no public range-update API.
- **Design consequence:** do not assume partial GPU sub-buffer uploads. The proposed design uses CPU-side incremental dirty updates but still performs one full `set_buffer` per layer only when that layer has dirty changes, and performs **zero** transform/buffer/AABB/upload calls on fully clean ticks. Per-instance `set_instance_transform` is recorded as an alternative, not the default.

## 3. Proposed dirty-tracking architecture (Phase 2 design — NOT implemented)

### Goals and non-goals

Goal: eliminate unnecessary far-band collection, transform/bounds/populate, upload, AABB and visibility work while preserving all current rendering/correctness semantics, proxy/material invariants, save format, and C++/hybrid determinism. No new filtering, spatial index, multithreading, renderer change, proxy swapping, or automatic decimation. Keep the existing full-rebuild path as the correctness fallback.

### Proposed state (runtime-only, not serialized)

Add manager-level runtime tracking, reset on construction/clear/load; no change to `SimState` save format or Rust FFI:

1. `bool far_full_rebuild_ = true;` — structural invalidation flag.
2. `bool far_has_focus_ = false; Vector3 far_last_focus_;` and `bool far_visuals_hidden_ = false;` — focus/enable/hide transitions.
3. Persistent per-archetype far membership: retain `ArchetypeRuntime::far_indices` between ticks instead of clearing it unconditionally, plus a global dense lookup `std::vector<int32_t> far_dense_index_` indexed by slot (value = index in that slot's archetype `far_indices`, `-1` invalid). This gives O(1) dirty slot -> buffer position mapping without per-archetype capacity-sized tables. Resize lazily when `sim_.capacity()` changes (spawn grow/load); reset entries on spawn/despawn/load/clear.
4. Runtime frozen-motion tracking (hybrid-safe manager-level, no change to `sim_tick` FFI):
   - per-slot moving flag/position map and `std::vector<uint32_t> moving_slots_` for FROZEN slots with nonzero velocity; updated on `spawn`, `despawn`, `set_entity_velocity`, `activate_index`, deactivation/`freeze_all_active`, `mark_unsynced`, `load_world` (one-time rebuild from loaded velocity/state), `clear_world`. This identifies which frozen slots' positions actually change on the next integration without scanning all capacity and without changing the Rust tick ABI.
   - Alternative: if Phase 4 profiling shows maintaining a moving list is disproportionately complex, a global `any_frozen_velocity_` flag plus full rebuild on any moving world is a simpler fallback (less benefit for sparse motion); see trade-offs.
5. Per-tick dirty scratch vector/indices for far members moved this tick; no persistent per-entity dirty bit required if gathered from `moving_slots_` after integration and cleared/consumed by `update_far_visuals()`.
6. Layer validity/hidden state check: per-tick O(archetypes + layers) check that existing layer `instance_id` resolves to a non-deleted node and whether its visibility matches expected; if externally deleted/recreated, set `far_full_rebuild_` (or force that layer's full restore) so existing T27 external-deletion semantics remain valid even on otherwise clean ticks.

### 1) What constitutes a dirty entity

- **Transform-dirty entity:** a FROZEN far-band member whose simulated position or slot yaw changed since the last uploaded far buffer. Currently position changes only through frozen integration (nonzero velocity) or manager write-back paths (deactivation/load) and yaw changes only via spawn/deactivation/load; structural paths are handled by full rebuild below. In the incremental path, after `run_tick` integration, each entry in the moving list that is a far member and remains inside the band marks that slot dirty. Active nodes, unsynced slots, non-far frozen slots, and non-moving far members are not transform-dirty.
- **Structural dirty event:** any event that can add, remove, reorder, globally retarget or invalidate far members/layers — see full-rebuild list below. Structural dirty implies full rebuild of membership plus all transforms/bounds/upload for affected archetypes (or all archetypes when global).
- **Clean tick:** far enabled with resolved focus, no structural invalidation, no dirty moving far member, and layer nodes valid. No members changed; all current far buffer contents, bounds, visible counts and visibility remain valid.

### 2) How dirty state is invalidated

Centralize invalidation in small helpers called from every mutation boundary (avoid scattered ad hoc booleans):

| Event | Invalidation |
|---|---|
| `spawn` / `despawn` | `far_full_rebuild_ = true`; clear/reset slot runtime flags (membership dense index, moving flag); `spawn` may grow capacity -> resize runtime arrays; handle recycled slot reset. |
| `set_entity_velocity(handle, v)` | Update moving tracking for that slot (frozen + nonzero => add/mark moving; zero => remove). No immediate far output change until integration; if active, velocity becomes relevant on later deactivation. |
| Frozen integration (`run_tick`) | After the existing C++/Rust integration call, iterate `moving_slots_` (not all capacity): for each live FROZEN slot, evaluate current distance/membership; if a non-member would enter band or a member would leave band, set `far_full_rebuild_ = true`; otherwise, if it is a member, add to this tick's dirty far indices. Defensive checks ignore stale/recycled/duplicate entries. |
| Activation (`activate_index`) / deactivation (`deactivate`, `freeze_all_active`, `release_node`) / `mark_unsynced` | `far_full_rebuild_ = true` (state/membership/position/yaw changes); update moving tracking (remove on ACTIVE/UNSYNCED; refresh from velocity when FROZEN). |
| `resolve_focus` / focus loss / `debug_set_focus` | Mark full rebuild; if resolved focus differs from `far_last_focus_`, full rebuild. Focus loss/no focus hides far visuals and clears memberships; if focus was unresolved mark hidden so repeated ticks do not repeat hide calls. `player_path` movement is caught by the focus comparison at tick. |
| Radius setters (`set_activate_radius`, `set_deactivate_radius`, `set_far_visual_radius`) | Mark full rebuild; `set_far_visual_radius <= activate_radius` / disable requests hide (perform once, clear membership; re-enable forces rebuild). |
| `register_archetype` (new archetype) | Mark full rebuild (new layer configuration); idempotent same-config re-registration/rejected calls do not mutate runtime and need no invalidation. Proxy/material config is immutable. |
| `load_world` / `clear_world` | `clear_world` hides far visuals once, clears all runtime tracking/member indices/moving list and resets state. After `sim_ = std::move(loaded)`, force `far_full_rebuild_ = true`, resize runtime arrays to loaded capacity, rebuild moving list from loaded frozen velocities/state; next tick rebuilds membership/layers. Save format unchanged. |
| `save_world` | No state change; `sync_active_for_save` writes active node transforms but active slots are not far members; no far invalidation required (hooks are state-only). |
| External far-layer deletion/recreation or layer node missing | Per-tick layer validation detects `ObjectID` null/queued deletion or new instance; mark layer/full rebuild so `ensure_far_instances` recreates hidden node and existing full path re-uploads buffer, AABB and visibility. Check current expected visibility and restore if needed to preserve existing behavior. |
| Signal/hook reentrancy | All manager mutators above set invalidation flags even when called from a synchronous signal during a tick; `update_far_visuals` decides based on flags/current SimState after transitions. `hook_call_active_` still blocks mutating APIs inside state hooks as today. |

### 3) How removed entities are cleared

- All membership removals (despawn, activation, leaving far range, focus/radius change, world clear/load) route through the full-rebuild fallback in Phase 4. Rebuild clears persistent `far_indices`/dense mapping and recollects current members in deterministic capacity order; `visible_instance_count(count)` hides the tail; when `count == 0`, layers are hidden once and no `set_buffer`/`set_custom_aabb` is called; if a layer becomes visible again later, full rebuild rewrites indices `[0, count)` and uploads before showing.
- Stale buffer slots beyond `visible_instance_count` are never rendered; they are overwritten by the next rebuild before becoming visible. No ghost transformations survive removal.
- If no far archetype has members, `hide_far_visuals(profile)` clears membership maps and hides layers once; `far_visuals_hidden_` avoids repeated hide calls on subsequent clean/disabled ticks (profiling visibility writes reflect only actual calls).
- Defensive: incremental path validates dense index `< far_indices.size()` and slot state/archetype before writing; any inconsistency falls back to full rebuild for that archetype/tick.

### 4) How bounds remain conservative

- Retained per-layer `AABB` is the last uploaded bounds (including the existing 0.01 float guard). Full rebuild recomputes the union from all current member transforms, as today.
- Incremental dirty path expands the retained bounds with the newly transformed conservative per-instance AABB (same `world_center/world_half` formula, no fixed margin) for each dirty entity and never shrinks bounds. Old dirty-entity extents were already inside the retained bounds; untouched members remain inside it. Therefore the uploaded AABB contains every visible instance and all previous/new positions.
- Bounds may grow conservatively over long motion runs without a rebuild; this can only reduce culling efficiency, never clip visible geometry. A periodic/full bounds rebuild is not required for correctness but can be triggered on structural rebuilds or later if profiling shows oversized bounds; Phase 4 should keep a simple full recompute on rebuild and expand-only on incremental updates.
- `set_custom_aabb` is called only when bounds changed (dirty layer/layer recreated/rebuild), not on clean ticks.

### 5) When a full rebuild is necessary

Full existing collect/transform/bounds/populate/upload path is required when:

- First far update / `far_full_rebuild_` set.
- Far disabled -> enabled, effective radius crossing, focus resolution changed or focus changed, activate/far radius setters.
- Any spawn/despawn, activation/deactivation/unsynced transition, world load/clear, free-all-active/focus loss.
- Any frozen moving slot crosses into/out of the far band (membership transition).
- Archetype registration adding layers, external far layer node deletion/recreation, invalid/rebuilt layer instance, or defensive membership-state inconsistency.
- Buffer capacity growth would be needed (cannot happen in incremental path when membership count unchanged, but defensive check falls back to rebuild if `dense_index >= capacity` or count > buffer capacity).
- Layer structure/config is immutable after registration; there is no proxy/layer swap hot path. Re-registration validation is a no-op or rejection and does not rebuild.

### 6) How a no-change frame avoids unnecessary work

- At tick start, `update_far_visuals` resolves enable/focus and validates only O(archetypes + layers) structural/layer-node state (cheap layer checks preserve external deletion restoration).
- If disabled/no focus: hide once if not already hidden; clear membership; return. Clean ticks do not re-enter per-layer hide loops.
- If clean (no structural invalidation, no frozen moving far dirty list, layer nodes valid): return **before** clearing far_indices, scanning capacity, resolving archetypes per slot, computing transforms, rebuilding bounds, calling `set_visible_instance_count`, `set_buffer`, `set_custom_aabb` or `set_visible`. Existing retained memberships/bounds/buffers/visible layers remain valid; `debug_stats().far_visual` is unchanged (sum of retained memberships).
- Unchanged/no-op frames therefore perform no far-slot scan, no per-entity transform/bounds/populate, zero `set_buffer` calls, zero upload bytes, zero AABB updates and zero visibility changes; only the small O(layer) validity check and existing integration/activation tick work (outside this far-band scope) remain.
- If only some frozen far members moved and membership stayed stable: iterate moving-member dirty list (proportional to moved members, not all frozen capacity), compute root transform once per dirty entity and write each layer's buffer slot at its dense index (layers share root transform; per-layer local transform applied per layer), expand bounds, then upload once per dirty layer, update AABB if changed; skip visible-count/visibility calls unless layer state changed. If all members moved this still avoids full capacity scan but must rewrite all entries as before; if only 1% move, only 1% transform/buffer-populate work and bounds expansion occurs, though each dirty layer still pays one full `set_buffer`.
- Direct movement path for future frozen position/yaw mutators should call a mark-dirty helper; currently only integration and structural transitions exist.

### 7) MultiMesh API implication

Confirmed above: no public partial range update; per-instance setters exist but are slower for large batches in the probe and may still cause full backend buffer updates. Therefore the design keeps **one whole-buffer `set_buffer` per dirty layer**, skips upload entirely on clean ticks, and tracks upload bytes/counts. Per-instance updates are deferred as a possible micro-optimization only if a C++ microbenchmark and backend profiling show a win for very small dirty sets; they are not part of the proposed first implementation.

### Alternatives and trade-offs

| Option | Pros | Cons | Recommendation |
|---|---|---|---|
| A. Minimal global clean-frame fast path only (invalidation flags + `any_frozen_motion`; otherwise existing full rebuild) | Smallest diff/risk; eliminates nearly all far CPU work on unchanged/no-focus/static ticks; no per-slot membership/moving maps | No transform/bounds savings on continuously moving sparse populations; any frozen motion forces full rebuild | Useful first merge slice / fallback; insufficient long-term for sparse motion |
| B. Proposed staged dirty tracking (clean fast path + persistent membership/moving list + incremental dirty-member transform/bounds/populate; full rebuild for structural/membership changes) | Large static/no-op win; scales with dirty count for stable membership; C++/hybrid parity without FFI change; full fallback preserves correctness; shared root transform across layers can also reduce multi transform duplication | More runtime state and invalidation paths to test; membership transitions/focus still full rebuild; bounds expand-only conservative; full `set_buffer` remains on dirty frames | **Recommended first implementation**, staged: A+B clean path first, then incremental member updates after isolated tests/benchmarks; keep fallback always available |
| C. Per-instance `set_instance_transform` for sparse changes instead of full `set_buffer` | In principle avoids copying padded full buffer for tiny dirty sets; API exists and updates one instance correctly | Probe shows 50k per-instance calls much slower than one bulk call; no partial range API; RenderingServer/backend may re-upload internal buffer anyway; per-layer/per-instance call complexity; target hardware untested | Reject as default; revisit only with C++ microbenchmark on target hardware and a specific small-dirty-count threshold |
| D. Spatial chunking/indexing / multiple MultiMeshes | Could avoid scanning/membership work under moving focus and localize updates | Explicitly out of Phase 2B-3 scope; adds renderer objects/draw calls and architecture complexity before measuring simpler dirty tracking | Defer until after Phase 2B-3 measurements on representative visibility/focus patterns |
| E. Modify Rust `sim_tick` FFI to report moved entities | Could avoid manager-level moving tracking | Changes public/internal FFI, Cargo tests, determinism surface; unnecessary because velocity/state mutations are manager-observable | Avoid; keep manager-level moving tracking |

## 4. API implications

- **Public GDScript API unchanged:** no new properties/methods required. `register_archetype()`/proxy contract, `spawn/despawn`, save/load v2 format, signals, activation/deactivation lifecycle, and `debug_stats()`/`debug_force_tick()` semantics remain unchanged.
- Existing `get_stage_profile()` remains opt-in and backward compatible; new detailed fields/counters are already added in profiling commit `88e8297`. Once optimization lands, `dirty_entities` becomes the actual updated dirty count (clean tick 0; structural rebuild far entity count), `transforms_written`/`multi_mesh_uploads`/`aabb_updates`/`buffer_upload_bytes`/`visibility_write` counts reflect avoided work, and `far_entities`/`far_layers` remain membership/visible-layer counts. T26's baseline assertion that an unchanged tick still reports full rebuild work will be updated to assert the new behavior (with an explicit fallback-rebuild test).
- **Rust/hybrid:** no FFI ABI change and no change to `sim_tick`; manager-level tracking must be identical in cpp and hybrid builds. Existing `BUBBLE_LOD_ACTIVE_PROFILE`/`sim_core_version` contract remains.
- **Proxy semantics:** unchanged; incremental updates must update every far layer for a dirty entity using the same per-layer transforms/materials/bounds; no runtime proxy swap or layer config mutation. Save/load reload/remap remains full rebuild.

## 5. Correctness risks and mitigations

| Risk | Mitigation / test |
|---|---|
| Missed invalidation path leaves stale far transform/membership (ghost/wrong pose) | Centralize invalidation helpers; route every public mutator/state transition through them; defensive full rebuild on inconsistent dense index; exhaustive lifecycle tests plus existing T1-T27. |
| Frozen motion not detected or moving-list desync (spawn/despawn/recycled slot/velocity zero<->nonzero/active deactivation/load/freeze_all) | Manager-level moving tracking updated at all velocity/state mutation sites; validate live state/velocity each iteration; rebuild from loaded state; test every transition and recycled-slot reuse; hybrid + cpp suites. |
| Entity enters/leaves far band without rebuild -> missing member or stale visible record | Compare moving slots against current membership/distance each tick; any crossing sets full rebuild; tests for enter, leave, enter active bubble, focus/radius changes, boundary epsilon. |
| Removed entity remains visible or buffer tail ghost | Structural removals use full rebuild; visible_instance_count updated; count=0 hides once; tests despawn/activate/leave-band/empty-band and layer re-show. |
| Incremental bounds accidentally shrink/clip | Never shrink on dirty path; expand only with new conservative world AABB; full recompute on rebuild; windowed parity/motion visual tests and custom-AABB corner containment tests. |
| External far layer deletion during clean/static tick ignored | Per-tick layer node validity/visibility check; force layer/full restore; existing T27 external deletion + new static-deletion test. |
| Buffer capacity/reallocation or dense-index mismatch (capacity growth, fewer entities, load different capacity) | Full rebuild handles growth/shrink/visible count; defensive fallback if index/capacity/state invalid; tests at power-of-two boundaries, 1023/1024/1025, despawn shrink, load capacity changes. |
| Focus/no-focus/hide repeated work or stale visibility | Track last applied focus and hidden state; focus change/no focus sets rebuild/hide; tests disabled radius, unresolved focus, focus_lost, re-enable. |
| Signal/hook reentrancy mutates state mid-tick | Invalidation helpers remain safe from signal handlers; do not hold pointers across signal emissions; after activation/deactivation transitions far update uses current flags/state; tests with handlers spawning/despawning/setting velocity during signals; state hooks still blocked from mutators. |
| Save/load byte compatibility or determinism regression | No save format/SimState change; runtime tracking reset/rebuilt after load; save/load roundtrip/fuzz tests; cpp/hybrid determinism hash and full suite in CI. |
| Profiling disabled path regression | Keep optimized path behind normal logic without clocks in disabled path; profile counters only under `profiling`; disabled/enabled parity tests; benchmark before/after with profiling disabled. |
| Renderer/backend differences or tail noise mistaken for gain | Visual parity on Forward+/Mobile/Compatibility, per-trial sample counts/ranges, disclose host/driver/timing caveats as in Phase 2B-2. |

## 6. Test plan (for Phase 4 after approval)

1. Keep T1-T27 intact (update T26 no-op performance expectation only after optimization is intentionally approved; new T28 dirty-state/lifecycle suite).
2. T28 dirty behavior:
   - unchanged static tick: counters show 0 dirty transforms/uploads/AABB updates/bytes, buffer/AABB/visible unchanged, `far_entities`/`debug_stats` unchanged; second tick clean repeatedly.
   - one moving frozen member inside band: only that entity's transform written/updated in each layer, other buffer entries unchanged, bounds contain old/new AABB, upload count per dirty layer, profile `dirty_entities=1`.
   - sparse vs all moving members; multi-layer shared root transform; non-uniform baseline rotation/scale.
   - moving frozen member leaves band / enters band / enters active bubble and back: full rebuild/state transitions; counts/bounds/visibility correct; layer hides when empty and re-shows.
   - focus change while static; focus loss/unresolved; radius changes (activate/deactivate/far) and disable/re-enable; hide once behavior via profile visibility counters.
   - spawn/despawn/recycled slot at far band; 300+ entities spanning 256 profiling chunk; capacity growth boundaries; shrink/despawn; layer deletion in clean state and while moving; T27 proxy cases all still pass.
   - save/load round trip (with proxy and no-proxy, v1/v2 compatibility), clear_world/load_world runtime reset; save byte-identical.
   - signal reentrancy mutation tests; hook refusals unchanged; disabled/enabled profiler data parity; external deletion/restore visibility.
3. `far_visual_motion` (or extended proxy parity) windowed active-reference pixel test for moving entities, cooperative focus/radius/visibility transitions, spawn/despawn, plus existing `far_proxy_parity.gd` and source parity unchanged; run Forward+/Mobile/Compatibility.
4. Run full headless suite on Godot 4.6/4.7.2/4.8 cpp+hybrid, determinism cpp/hybrid hashes, MSVC/CMake/CI matrix.

## 7. Benchmark plan (Phase 5, after implementation)

Extend the rendering benchmark/runner with optional stage profiling and deterministic scenarios while keeping existing Phase 2A/2B comparisons:

- **Counts/archetypes:** 10k, 25k, 50k; single- and multi-mesh; source and proxy far geometry where relevant (proxy primary for far-band CPU attribution).
- **Primary scenarios:** existing `frozen_far` and `mixed`; unchanged/no-op frames (fixed focus, zero velocity — should show zero far transforms/uploads/AABB/bytes on steady ticks after warm-up); controlled movement (e.g., all far members moving while remaining in band; sparse moving subset such as 1%/5% to measure dirty-scaling); mass activation/deactivation (toggle focus/radii or activate many entities then re-freeze, verifying correct full-rebuild fallback and runtime cost); optionally bounded 100k proxy only after verifying stable on this GPU/host.
- **Metrics per trial:** frame mean/p50/p95/p99/max; average FPS and 1% low; CPU process and CPU render submission; GPU mean/p95 where available; per-stage CPU (collect/resolve, transform, populate, bounds, buffer grow/upload, AABB, visibility); upload counts and bytes; AABB update count; buffer reallocations/capacity; `dirty_entities`/`transforms_written`; draw calls/primitives; memory counters; per-trial sample counts/ranges.
- **Method:** multiple independent fresh processes per cell with warm-up excluded, same host/settings; report medians and ranges, disclose host throttling/driver failures/missing GPU timers/insufficient samples; do not present noisy/sample-limited p95/p99 as reliable; compare against this profiling commit baseline and its historical Phase 2B-2 rendered evidence separately.
- **Expected validation:** clean-tick profile counters must show 0 uploads/bytes/AABB updates/transforms written; movement scenarios show dirty_entities < far_entities (sparse) and bounded work; visual parity and correctness suites must pass on all backends.

## 8. Expected complexity and fallback strategy

- **Instrumentation/profiling (already implemented locally in `88e8297`):** ~300 net C++ lines for detailed opt-in stages/counters + profiling script + T26 assertions/docs; disabled path unchanged; 208 headless checks pass; proxy parity spot-check passes; cpp and hybrid builds/tests pass locally.
- **Phase 4 Stage A — clean/no-op fast path + invalidation/moving tracking (smallest safe optimization):** estimated ~150-250 lines C++ (flags/helpers/moving tracking, layer validity check, update_far_visuals branch), plus tests; risk low-moderate; primary benefit static/no-op frames and focus/disabled repeated-hide calls.
- **Phase 4 Stage B — membership-stable incremental dirty member transform/bounds/populate + per-entity root transform reuse across layers:** estimated additional ~150-250 lines C++ plus runtime dense map/membership state and tests; moderate risk; benefits sparse/controlled moving populations; still full `set_buffer` per dirty layer.
- **Fallback strategy:** keep the current full collect/rebuild path intact behind `far_full_rebuild_` and defensive validity checks; any unsupported/ambiguous structural transition, membership change, stale/invalid runtime state, layer recreation, or future mutation path calls full rebuild. Never trade correctness for skipping work; visual parity and T1-T28/lifecycle tests are gates.
- **Stop point:** no Stage A/B code has been written. Awaiting explicit design approval before implementing the optimization.

## 9. Raw evidence paths

- `docs/evidence/2026-12-19-far-band-profiling/profiling-summary.md` / `.json` — aggregated 3-trial headless+windowed results and per-trial ranges.
- `docs/evidence/2026-12-19-far-band-profiling/headless/run-{1,2,3}.txt` — raw profiling harness logs (120 steady ticks + setup + disabled control per case).
- `docs/evidence/2026-12-19-far-band-profiling/windowed/run-{1,2,3}.txt` — windowed Forward+ cross-check logs.
- `docs/evidence/2026-12-19-far-band-profiling/mm-api-probe-forward-plus.txt` — MultiMesh/RenderingServer API method lists and per-instance vs full-buffer behavior/cost probe.
- Source instrumentation/harness commit: `88e82972cd4ef80f102383f7ead28c7948673da9` (initially local; subsequently pushed on branch `phase2b-3-far-band-dirty`, remote head `d4bb819` at the time of the D1-D11 cleanup).