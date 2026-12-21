# Far-band clean fast path and incremental dirty tracking (Phase 2B-3, 2026-12-19)

Status: **Implementation, audit fixes, first and second independent-review follow-up, release-build continuous-focus validation and final local verification complete. Remote branch `phase2b-3-far-band-dirty` head `d4bb81904f6551d67697fa69f5509a99a3a21aa4` is pushed and CI-green: push run `50525665253` and PR run `50525671297` both completed success with 14/14 jobs each (earlier `d99f0ce` runs `50519412089` / `50519417748` were also 14/14 green). PR #6 remains open; merge and release have not been authorized. The three corrective commits `7756f4f` (release benchmark/evidence), `963bf4f` (test-script BOM removal) and `d4bb819` (documentation clarifications) are pushed; the documentation/evidence-only D1-D11 cleanup edits are not part of a pushed commit and make no new CI claim.** Fix commit `ff36652` addressed the earlier audit findings in section 9. Section 10 records the first review follow-up; section 11 closes the second independent review comments with release-build timing evidence, release assertion verification and documentation corrections. Section 12 records the D1-D11 final review cleanup. Raw historical benchmark evidence was not altered by later fixes.

Starting point: `1ea2757` (`docs: record far-band profiling baseline and dirty-tracking design`), with `origin/main` at `c8aa082`. The approved profiling baseline and design are in [`far-band-profiling-2026-12-19.md`](far-band-profiling-2026-12-19.md) and [`evidence/2026-12-19-far-band-profiling/`](evidence/2026-12-19-far-band-profiling/profiling-summary.md).

## 1. Summary

This phase adds a runtime-only far-band clean fast path and membership-stable incremental dirty updates to `BubbleLODManager`:

- Unchanged ticks with valid far layers now skip far slot scanning, transform/bounds/population, `MultiMesh.set_buffer()`, custom-AABB and visibility work. Only cheap O(archetypes + layers) layer-node validation, the unchanged simulation tick work, and profile bookkeeping (when opt-in profiling is enabled) remain.
- Frozen moving slots are tracked by every manager mutation path without changing Rust FFI. When no membership/focus/structural invalidation occurred and moving slots stay in their bands, only their root transforms are computed (once per entity) and written at their exact dense buffer positions; each affected layer still performs **one full packed-capacity `set_buffer()` call** (no partial GPU range upload exists in the MultiMesh API).
- Structural changes, membership crossings, focus/radius changes, external layer deletion/hiding, load/clear, and bounded-bounds refreshes use the existing full rebuild path. Conservative layer boundaries expand on dirty updates and trigger an exact recompute on the next full rebuild after 600 dirty updates or when the conservative diagonal exceeds 2x the last exact diagonal.
- Existing full-rebuild behavior, public method signatures/properties/signals, save format v2, proxy/material rules, overlays, transforms, bounds guard, lifecycle hooks/signals, and opt-in profiling semantics are preserved. The one script-visible API-surface change is additive: `get_stage_profile()` keeps its signature and original 13 keys and adds 24 detailed Dictionary keys (12 timings + 12 counters; 37 total), so callers enumerating all keys see new entries. No Rust FFI, ECS, renderer, spatial indexing/chunking, multithreading, decimation, or proxy-swap changes were made.

Key measured outcomes (details in sections 6-7, with host/sample caveats). Unless explicitly identified as release-build data in section 11.1, the headless profiler and rendered results below are debug-configured (`template_debug`, `DEBUG_ENABLED`) extension-build measurements on the documented single Windows 10 / AMD A9-9420 host; release-build results are not combined with these debug measurements.

- **Headless clean frozen-far ticks (`template_debug` build, headless):** 50k single disabled tick fell from 10.247 ms to 0.652 ms median (**-93.6%**); 50k multi from 18.846 ms to 0.770 ms (**-95.9%**). Steady profiling counters are all zero for scans, transforms, uploads, AABB updates, upload bytes and visibility writes on clean ticks.
- **Headless sparse movement (`template_debug` build, headless; 500 of 50k far members moving, membership stable):** 1.750 ms single / 2.653 ms multi, with 500 dirty members and 500/1000 transforms written; however each affected layer still uploaded its full packed buffer (3,145,728 B/tick single, 6,291,456 B/tick multi, 1/2 uploads). The fixed full-buffer upload plus tick overhead dominates sparse movement at this scale.
- **Rendered Forward+ proxy 50k multi frozen-far (`template_debug` build; official Godot 4.7.2-stable console; Windows 10 19045; AMD A9-9420 / Radeon R5 M330; Vulkan 1.2.170; 1280x720; proxy geometry; 2 trials current vs 3-trial historical baseline):** against the historical Phase 2B-2 proxy baseline from a different session, frame mean was 146.76 -> **27.57 ms** median (current trial range 27.57-27.57), CPU process mean 142.01 -> **1.42 ms**, GPU mean 21.96 -> 24.93 ms. The current host GPU was slower on matched cells (see caveat), so frame times include GPU/host-load effects and are not pure CPU improvements; the CPU-process reduction is the CPU-side metric, and clean-frame elimination removed the previous CPU bottleneck on this host.
- **Mixed static (same rendered `template_debug` host/runtime/backend as above):** far-band steady counters are all zero while active-node/activation work remains; 50k mixed CPU process mean is 14.92 ms single / 13.36 ms multi vs historical baseline 39.02 / 66.93 ms, with current GPU slower (79.14 / 77.94 ms vs 64.56 / 63.96 ms), so frame mean is higher on this host. Frame times include GPU/host effects and are not pure CPU measurements.
- **All-moving and transitions (`template_debug` headless/rendered runs on the documented host):** all-moving uses shared root transforms across layers and bounded bounds expansion, but still uploads every affected layer's full buffer each tick; transition focus toggles show clean ticks between periodic full-rebuild spikes (profile max dirty 50,000, max upload bytes 3,145,728/6,291,456, clean median 0). The 100k Forward+ proxy moving cells completed 6/6 functional checks but overloaded the benchmark driver (4 ticks/frame cap, only 9-11 samples for moving cells); static/sparse 100k cells were stable. These rendered frame numbers are host-specific and not a general performance claim.

### Five requested refinements

| Refinement | Implementation and evidence |
|---|---|
| Audit every position/yaw/state mutation path, including teleports/restores/signals/callback mutations | Central invalidation/moving helpers are called from radius setters, `register_archetype`, `spawn`, `despawn`, `set_entity_velocity`, `activate_index`, `deactivate`/`freeze_all_active`, `mark_unsynced`, `load_world`/`clear_world`, focus changes, and external layer validation. Active-node transforms/teleports/restores are captured on deactivation write-back before full rebuild; T28 covers teleport in activation callbacks, signal-driven spawn/velocity, active/far transitions, load with velocity, and PoolRoot/focus/radius recovery. |
| Exact global slot-to-dense-index invariant (ownership, recycled slots, duplicates, capacity) | Runtime-only `far_dense_index_[slot]` maps to the exact dense index in the owning archetype's `far_indices`. `validate_far_membership_invariant()` checks capacity, frozen state, owning archetype, in-band membership, unique dense index back-reference, duplicates/count conservation and no extra positive dense entries; debug builds `DEV_ASSERT` it after every full rebuild. It is one-directional (does not scan for omitted in-band FROZEN members) and is not called after incremental updates (section 13). T28 recycles/despawns slots, exercises 300+ chunk boundaries and 512 capacity padding, membership transitions, and ownership checks across archetypes. |
| Bounded conservative AABB growth with exact recompute | Full rebuild stores raw exact union and exact diagonal; incremental updates only `expand_to` per new transform, upload the existing 0.01-guarded copy only when changed, and force the next tick's full rebuild at 600 dirty updates or 2x conservative diagonal. T28 pins periodic 600-tick and earlier 2x-growth recompute with shrink; `far_dirty_parity.gd` checks transformed corners against the custom AABB. |
| Preserve external-deletion/PoolRoot/focus-loss/radius/load-clear/signal recovery | Clean/incremental pre-validation checks layer node instance/queue/visibility/bounds/capacity, including empty-archetype un-hiding; missing/hidden layers force full rebuild. Focus loss/no-focus/disabled ticks hide once; PoolRoot is recreated on parking/deactivation; radius changes invalidate; load/clear reset runtime state and rebuild moving tracking from loaded velocity. T24/T27/T28 and dirty parity cover these paths. |
| Benchmark clean ticks and sparse movement separately; report affected layers/full-buffer uploads honestly | Profiling counters now distinguish clean (0 dirty/layers/uploads), sparse (`dirty_entities=1%`, affected layers still upload full buffer) and full rebuild/all-moving. New headless and rendered scenarios cover static `frozen_far`/`mixed`, sparse movement, all-moving, and transitions; summaries report upload counts, upload bytes, AABB updates, reallocations, transforms written and slots scanned. No partial-upload claim is made. |

## 2. Implementation summary

### Existing public/runtime contracts preserved

- `register_archetype(name, scene, pool_size, far_proxies={})`, proxies, source material authority, overlays, layer transforms/bounds, active restoration, lifecycle signals, hooks, save format v2 and Rust `sim_tick` FFI are unchanged.
- `ArchetypeRuntime::far_layers`, new tracking fields and scratch buffers are runtime-only; no serialization format changes.
- Profiling disabled path keeps zero per-entity clocks and production loops; the clean fast path returns before scan/transform/bounds/upload/AABB/visibility work. Profiling-enabled detailed stages remain opt-in and split/chunked.
- `get_stage_profile()` is the sole script-visible API-surface change: its method signature is unchanged and its original 13 keys remain, but the returned Dictionary adds 24 keys (12 detailed timings + 12 counters; 37 total). Callers enumerating all keys observe the additions; no new public method, property or signal was added.

### Runtime tracking and invariant

- `FarLayer` retains raw conservative `bounds`, `has_bounds`, `exact_bounds_diagonal`, `dirty_bounds_updates`; `ArchetypeRuntime` retains persistent `far_indices` plus per-tick `dirty_far_indices` scratch.
- Manager state: `far_full_rebuild_`, `far_membership_valid_`, `far_visuals_hidden_`, `far_last_focus_`/`far_has_last_focus_`, `far_dense_index_`, moving tracking (`moving_slot_index_`, `moving_slots_`), and reusable root-transform scratch vectors.
- Invariant while `far_membership_valid_`: for every slot `s`, `far_dense_index_[s] == k` iff `s` is the unique slot at `archetype.far_indices[k]` of `s`'s owning archetype, `s` is `FROZEN`, has far layers, and satisfies `activate_radius < distance <= far_visual_radius`; all entries are owner-matched/unique and capacity bounds hold.
- Structural invalidation sets `far_full_rebuild_ = true, far_membership_valid_ = false`; full rebuild clears/rebuilds membership and dense indices deterministically in capacity order and runs the limited debug-only `DEV_ASSERT(validate_far_membership_invariant(p_focus))` under `DEBUG_ENABLED`. That validator checks listed members and positive dense-entry counts but is one-directional (it does not scan for omitted in-band FROZEN members) and runs only after full rebuilds, not after incremental updates; see `docs/architecture.md` and section 13.

### Tick paths

1. **Disabled/no-focus/focus-lost path:** hides far visuals once (`far_visuals_hidden_`) and clears membership/dense/bounds tracker; repeated disabled/no-focus ticks only reset tracking flags without per-layer calls. Focus restoration or enabling invalidates and rebuilds.
2. **Clean fast path (valid membership, no focus change, no structural invalidation):** validates every archetype's layer node existence/queued deletion/local visibility, raw bounds presence and capacity; empty archetypes detect external un-hiding so layers are hidden again. Scans only the manager-maintained moving-slot list to detect band crossings and collect dirty far members; if none, returns before transforms/bounds/uploads/AABB/visibility. No full-capacity scan occurs.
3. **Membership-stable incremental path:** scans moving slots, verifies dense ownership/state/archetype for dirty far members (falls back to full rebuild if inconsistent), computes each dirty entity's root transform once per archetype, updates every affected layer's CPU buffer at dense indices, expands conservative raw bounds, uploads one full `set_buffer` per affected layer, calls `set_custom_aabb` only when raw bounds changed, and updates bounds-growth counters. Root transform reuse avoids recomputing the same rotated baseline basis per layer for multi-layer archetypes.
4. **Full rebuild fallback:** first update, focus change/loss/restoration, radius changes, spawn/despawn, activation/deactivation/unsynced, membership crossing, new archetype registration, load/clear, external layer deletion/hiding/invalid state, and bounded-bounds refresh clear/rebuild `far_indices` + dense map, run existing collect/transform/populate/bounds/upload/visibility, store exact raw bounds and diagonal, reset dirty counter, and run the limited debug-only membership invariant check (section 13).

### Mutation audit highlights

- `spawn` (including recycled slots) grows runtime arrays, clears stale dense/moving state and invalidates; `despawn` clears moving/dense and invalidates; `set_entity_velocity` refreshes moving membership immediately; active slots are removed from moving tracking and re-added on freeze if their slot velocity is non-zero.
- Deactivation and `freeze_all_active` write back live node global position and slot yaw, release/park the node, refresh moving tracking from velocity, then invalidate; this captures active teleports/restores/callbacks before far output.
- `mark_unsynced` removes moving tracking and invalidates; load/clear resets all runtime tracking and rebuilds moving slots from loaded frozen velocities (loaded snapshots convert ACTIVE to FROZEN in `deserialize`).
- Signals/hooks called during deactivation/activation run synchronously before `update_far_visuals`; manager mutators update flags/membership so the same tick's far update reflects spawn/teleport/velocity mutations. Hook mutator refusals remain unchanged.
- External far-layer node freeing/queue-freeing on clean ticks is detected by stored `ObjectID`/queued-deletion validation; with far members, a later full rebuild creates a replacement under the manager (empty-membership recreation is deferred until a non-empty rebuild). Direct local `visible` changes are detected via local `is_visible()` and restored or hidden as supported. The clean validator does not check parent, `is_inside_tree()` or `is_visible_in_tree()`; reparenting or detaching a live far-layer node is unsupported and not detected or repaired. `PoolRoot` is recreated lazily when parking active nodes, and `hide_far_visuals_if_needed` no longer repeatedly touches layers.
- **External far-layer mutation and reparenting contract:** BubbleLOD recovers supported external deletion (free/queue-free) of far-layer nodes and direct local visibility toggles, but does not detect or repair external reparenting/detaching of a live layer node, and does not promise to repair arbitrary external modifications to retained MultiMesh internals (buffer contents, `visible_instance_count`, custom AABB, or replacing a node's MultiMesh/mesh/material resource) made outside manager APIs. The clean validation checks stored `ObjectID`/queued state/local `is_visible()`/bounds/capacity, not parent or tree visibility; a reparented or detached live node is not reattached, and a full rebuild updates the same ObjectID node rather than creating or reparenting a replacement. Because clean ticks intentionally skip per-layer uploads/visibility/AABB writes, retained buffer contents/`visible_instance_count`/custom AABB are overwritten by a later full rebuild triggered through a supported invalidation (focus/radius change, structural entity transition, load_world, membership crossing, etc.), and an incremental upload affecting that layer also writes the retained full CPU buffer (plus the guarded custom AABB when retained bounds changed). Replacing retained layer-node MultiMesh/mesh/material resources requires a new archetype/world or manager configuration; ordinary same-archetype re-registration is an idempotent no-op and does not resynchronize far visuals. The manager assumes retained MultiMesh state is manager-owned between rebuilds.

## 3. Commits, files, and evidence

| Commit | Purpose | Files |
|---|---|---|
| `88e8297` | Opt-in detailed far-band profiling instrumentation and harness | `src/bubble_lod_manager.h/.cpp`, `demo/test/run_tests.gd`, `demo/test/profile_far_band.gd`, `docs/api.md`, `docs/architecture.md`, `doc_classes/BubbleLODManager.xml` |
| `1ea2757` | Profiling baseline report and approved design/evidence | `docs/far-band-profiling-2026-12-19.md`, `docs/evidence/2026-12-19-far-band-profiling/` |
| `f4a3848` | **Core Phase 2B-3 implementation**: clean fast path, persistent membership/dense invariant, moving-slot tracking, incremental dirty updates, conservative bounded bounds, fallback invalidation, T26/T28 tests, API/architecture docs | `src/bubble_lod_manager.h/.cpp`, `demo/test/run_tests.gd`, `doc_classes/BubbleLODManager.xml`, `docs/api.md`, `docs/architecture.md` |
| `8085d8f` | Windowed motion/dirty parity verification | `demo/test/far_dirty_parity.gd` |
| `fc03b61` | Benchmark scenario/profiling tooling and evidence harness | `demo/test/far_benchmark_scenarios.gd`, `demo/test/profile_far_band.gd`, `demo/test/rendered_benchmark.gd`, `tools/summarize_far_profile.py`, `tools/summarize_rendered_benchmark.py` |
| `ff36652` | **Post-audit fixes:** defer post-integration moving-slot retirement, fix moving-list compaction inverse indices and defensive swap-remove, add debug moving-list invariant and five T28 regression checks | `src/bubble_lod_manager.h/.cpp`, `demo/test/run_tests.gd` |
| This post-audit docs/evidence commit | Final report, corrected benchmark documentation, external MultiMesh-mutation contract, post-audit test evidence | `docs/far-band-dirty-tracking-2026-12-19.md`, `docs/architecture.md`, `docs/api.md`, `docs/evidence/2026-12-19-far-band-dirty/post-audit-fixes/` |

At the time of that post-audit report no commits had been pushed (`origin/main` remains `c8aa082`). Those commits were subsequently pushed on branch `phase2b-3-far-band-dirty` (remote head `d4bb819` at the time of the D1-D11 cleanup; PR #6 open, unmerged). The benchmark commit recorded in rendered run metadata is `fc03b61` with tracked worktree clean at measurement; historical raw benchmark evidence/run logs were left untouched.

## 4. Correctness verification

Pre-audit verification logs are under [`docs/evidence/2026-12-19-far-band-dirty/verification/`](evidence/2026-12-19-far-band-dirty/verification/). Historical post-audit fix verification logs are under [`docs/evidence/2026-12-19-far-band-dirty/post-audit-fixes/`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/) and correspond to commit `ff36652` (246 checks). Final review-follow-up verification logs are under [`docs/evidence/2026-12-19-far-band-review/`](evidence/2026-12-19-far-band-review/) and are summarized in section 10.8 (249 checks).

### Headless suites and determinism

| Run | Result | Log |
|---|---|---|
| Godot 4.7.2-stable, cpp template_debug (MinGW GCC 16.2.0), 246 checks | `TESTS PASS (0 failures)` | [`tests-godot-4.7.2-cpp.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/tests-godot-4.7.2-cpp.txt) |
| Godot 4.7.2-stable, hybrid template_debug (Rust GNU staticlib + MinGW), 246 checks | `TESTS PASS (0 failures)` | [`tests-godot-4.7.2-hybrid.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/tests-godot-4.7.2-hybrid.txt) |
| Godot 4.6-stable, cpp, 246 checks | `TESTS PASS (0 failures)` | [`tests-godot-4.6-cpp.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/tests-godot-4.6-cpp.txt) |
| Godot 4.8-stable, cpp, 246 checks | `TESTS PASS (0 failures)` | [`tests-godot-4.8-cpp.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/tests-godot-4.8-cpp.txt) |
| Determinism cpp (`determinism.gd`, 1000 entities x 10,000 ticks) | hash `-5838515512877347396` | [`determinism-cpp.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/determinism-cpp.txt) |
| Determinism hybrid | same hash `-5838515512877347396` | [`determinism-hybrid.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/determinism-hybrid.txt) |

T26 covers detailed profiling counters, disabled/enabled equivalence, clean-tick zero far work, sparse incremental update and 300-entity multi-chunk/capacity padding (8 PASS lines). T27 remains 38 proxy checks. T28 now adds 36 checks (31 original lifecycle/dirty checks plus 5 post-audit moving-list/signal regressions; coverage described in section 1 and below). Total final suite: 246 checks, 0 failures/errors, including existing T1-T27 regressions. Pre-audit logs with 241 checks remain under `verification/` for history; final post-audit logs are under `post-audit-fixes/`.

### Windowed parity (Godot 4.7.2 unless noted)

| Verification | Result | Evidence |
|---|---|---|
| New dirty/motion parity (`far_dirty_parity.gd`, 3 cases: sparse multi source, all-moving multi proxy, clean layer-deletion recovery) on Forward+, Mobile, Compatibility | PASS 3/3 each backend; transform error 0.0, bounds/static-unchanged/deleted checks true. Clean recovery case 0/921,600 differing pixels (max delta 0). Moving multi cases had edge raster differences under the existing 0.4% tolerance (0.03-0.13% of pixels; coverage matches within tolerance; transforms/bounds exact). | [`dirty-parity-forward_plus.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/dirty-parity-forward_plus.txt), [`dirty-parity-mobile.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/dirty-parity-mobile.txt), [`dirty-parity-gl_compatibility.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/dirty-parity-gl_compatibility.txt) |
| New dirty/motion parity on Forward+ with Godot 4.6-stable and 4.8-stable | PASS 3/3 each | [`dirty-parity-forward_plus-godot-4.6.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/dirty-parity-forward_plus-godot-4.6.txt), [`dirty-parity-forward_plus-godot-4.8.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/dirty-parity-forward_plus-godot-4.8.txt) |
| Existing proxy parity (`far_proxy_parity.gd`, 7 cases: single, nested, multi, partial, root, overlay, null-material) on Forward+, Mobile, Compatibility | PASS 7/7 each; **0/921,600** differing pixels, max delta 0, xform error 0.0, bounds/materials/overlays/proxy-use true | [`proxy-parity-forward_plus.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/proxy-parity-forward_plus.txt), [`proxy-parity-mobile.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/proxy-parity-mobile.txt), [`proxy-parity-gl_compatibility.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/proxy-parity-gl_compatibility.txt) |
| Proxy parity on Forward+ Godot 4.6/4.8 | PASS 7/7 each, 0 differing pixels | [`proxy-parity-forward_plus-godot-4.6.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/proxy-parity-forward_plus-godot-4.6.txt), [`proxy-parity-forward_plus-godot-4.8.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/proxy-parity-forward_plus-godot-4.8.txt) |
| Existing source parity (`rendered_benchmark.gd --verify-only`, 4 cases: single, multi, nested transform, large offset bounds) on Forward+, Mobile, Compatibility | PASS 4/4 each; **0/921,600** differing pixels, max delta 0, xform error 0.0, bounds/transitions/hidden checks true | [`source-parity-forward_plus.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/source-parity-forward_plus.txt), [`source-parity-mobile.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/source-parity-mobile.txt), [`source-parity-gl_compatibility.txt`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/source-parity-gl_compatibility.txt) |

### T28 coverage added

T28 (31 checks) covers: clean-tick zero counters/buffer/AABB/visibility equality; sparse movement updates one member, expands bounds and uploads full buffer; stopping movement returns to clean ticks; multi-layer update touches only affected layers; archetype ownership isolation; despawning/recycled-slot spawn full rebuild and dense ownership after reuse (300+ capacity path covered by T26); entering/leaving far band and moving into active bubble; focus changes/empty band/external hiding behavior; radius disable/hide-once/re-enable and `activate_radius` membership changes; `player_path` focus loss/restoration open/close behavior; external clean-tick layer deletion and hiding recovery; PoolRoot deletion in clean far state and recreation on deactivation; `save_world`/`load_world` runtime reset with loaded velocity; signal-driven active-node teleport, spawn and velocity mutation invalidation; periodic 600-dirty-update exact bounds rebuild then incremental resume; earlier 2x-diagonal growth exact recompute with bounds shrink.

## 5. Benchmark methodology and caveats

- **Machine:** Windows 10 19045, AMD A9-9420 Radeon R5 (2 cores/2 logical), AMD Radeon R5 M330, Godot 4.7.2-stable console, Vulkan 1.2.170 Forward+ primary; Mobile Vulkan and OpenGL ES 3.0 Compatibility 10k cross-checks. 1280x720 window, VSync off, max_fps 0, MSAA/AA/TAA/SSAO/SSIL/SDFGI/glow/fog off, shadowless sun; fixed camera/field/seed from the existing benchmark.
- **Geometry:** proxy far geometry (single 80 primitives/entity, multi 82) is primary for far-band CPU attribution; active entities retain source geometry (4,224/4,228 primitives). Existing source/proxy parity is verified above; the historical Phase 2B-2 source-vs-proxy evidence remains in [`far-visual-proxies-2026-12-19.md`](far-visual-proxies-2026-12-19.md). Proxy cells verify configured==verified layers and exact mesh/surface/primitive counts every frame; all cells passed exact primitive count assertions.
- **Headless profile matrix:** `profile_far_band.gd` via `template_debug` cpp build, 3 independent processes, 120 profiling steady ticks + 120 disabled control ticks per case, counts 10000/25000/50000, single/multi, scenarios `frozen_far`, `frozen_far_sparse` (1% of far members moving), `frozen_far_moving`, `mixed`, `mixed_sparse`, `mixed_moving`, `transitions` (focus toggle every 15 ticks; counts constant). Raw logs [`profile_headless/run-1.txt`](evidence/2026-12-19-far-band-dirty/profile_headless/run-1.txt), [`run-2.txt`](evidence/2026-12-19-far-band-dirty/profile_headless/run-2.txt), [`run-3.txt`](evidence/2026-12-19-far-band-dirty/profile_headless/run-3.txt); summaries [`profile-summary.json`](evidence/2026-12-19-far-band-dirty/profile-summary.json), [`profile-summary.md`](evidence/2026-12-19-far-band-dirty/profile-summary.md). Profiling-enabled stage timings include split/chunk instrumentation overhead (~16-17% in the baseline report); the disabled tick column is the normal-path cost. **Caveat:** one of the three headless trials had host spikes (moving 50k single disabled: trial-1 mean 35.58 ms / max 136.38 ms vs clean trials ~11.8 ms; moving 50k multi disabled: trial-1 mean 42.36 ms / max 143.3 ms vs clean trials ~14.9 ms); medians/ranges include it.
- **Rendered matrix:** Forward+ proxy, 84 independent fresh-process runs = 42 cells x 2 trials/cell (7 scenarios x 3 counts x 2 archetypes), counts 10000/25000/50000, single/multi, all 7 scenarios. Run metadata commit `fc03b61`, clean tracked worktree. These renders used the `template_debug` extension build on the official Godot 4.7.2-stable console runtime at 1280x720 on the documented single Windows 10 / AMD A9-9420 / AMD Radeon R5 M330 host (Forward+ Vulkan 1.2.170); frame times include GPU and host-load effects and are not pure CPU measurements. Raw logs/JSONL/run-set are under [`rendered_forward_plus_proxy/`](evidence/2026-12-19-far-band-dirty/rendered_forward_plus_proxy/frozen/run-set.json); combined 42-cell summary [`rendered-forward-plus-proxy-summary.md`](evidence/2026-12-19-far-band-dirty/rendered-forward-plus-proxy-summary.md) / [`.json`](evidence/2026-12-19-far-band-dirty/rendered-forward-plus-proxy-summary.json). Warm-up 1.5 s, target 3.0 s, min 5 samples, max 15 s; sample counts/ranges are in the summary. GPU timer available on Vulkan, unavailable on Compatibility (JSON null).
- **Historical baseline caveat:** Phase 2B-2 numbers (`5d34d0c`, 3 trials) were collected on the same machine model earlier but current GPU timings on matched static cells are ~11-23% slower (e.g. mixed 50k single GPU 64.56 -> 79.14 ms); treat absolute frame comparisons across dates as host-sensitive and use per-tick headless/profile and CPU-process metrics for optimization attribution. Current renders use 2 trials/cell vs historical 3; ranges are reported, not p95/p99 as reliable estimates for small-sample cells.
- **Moving scenarios:** sparse selects every 100th far member in spawn order (1%); all-moving moves every far member. Velocities are deterministic, horizon-safe paths that keep membership stable during the measured window (outward radial for frozen-far; inward/tangent for mixed). Transitions toggles focus between origin and `(150,0,150)` every 15 ticks with all entities staying in the 2000 m far band. These scenarios intentionally isolate dirty-member updates and full-rebuild fallback; arbitrary real gameplay crossing events and active/far thrash are correctness-tested in T28/dirty parity, not this performance matrix.
- **No partial GPU uploads:** every dirty layer performs one full `MultiMesh.set_buffer()` of its full packed capacity (`capacity * 12` floats), including hidden tail capacity. Clean ticks perform zero uploads. Per-instance `set_instance_transform` was not used (API probe showed 50k per-instance calls ~13 ms vs bulk ~3.6 ms and no range-update API).
- **CI remainder:** The historical `de8bbdd` branch/PR CI runs were green (14/14 jobs). The review-follow-up commits (`48868d9`, `6a3df4f`, `d99f0ce`) were subsequently pushed as part of `d4bb819`; CI for `d4bb819` (runs `50525665253` / `50525671297`) completed success with 14/14 jobs each. Local verification re-used `template_debug` compiler flags (including `-DDEBUG_ENABLED`), covered cpp/hybrid 4.7.2 and cpp 4.6/4.8 suites, determinism, dirty/motion and source/proxy parity on all three render backends, and the continuous-focus benchmark; section 10.8 lists the evidence.

## 6. Headless profiling results

Full per-stage/counter summaries are in [`profile-summary.md`](evidence/2026-12-19-far-band-dirty/profile-summary.md) and range/raw data in [`profile-summary.json`](evidence/2026-12-19-far-band-dirty/profile-summary.json). Values below are medians across the three trials; disabled tick ranges are in brackets. "Upload" columns are full-buffer `set_buffer` calls/bytes, not partial uploads. All values in sections 6.1-6.2 are `template_debug` headless extension-build measurements on the documented single Windows 10 / AMD A9-9420 host (proxy geometry), not release-build results.

### 6.1 Clean frozen-far ticks vs Phase 2B-2 baseline (headless, proxy geometry)

| Arch | Count | Baseline disabled tick ms | Current disabled tick ms (range) | Reduction | Baseline upload bytes/tick | Current upload bytes/tick | Current slots/transforms/uploads/AABB |
|---|---:|---:|---:|---:|---:|---:|---|
| single | 10000 | 2.007 | 0.121 (0.086-0.124) | 94.0% | 786,432 | 0 | 0 / 0 / 0 / 0 |
| single | 25000 | 4.972 | 0.270 (0.269-0.342) | 94.6% | 1,572,864 | 0 | 0 / 0 / 0 / 0 |
| single | 50000 | 10.247 | 0.652 (0.621-0.790) | 93.6% | 3,145,728 | 0 | 0 / 0 / 0 / 0 |
| multi | 10000 | 3.752 | 0.117 (0.117-0.117) | 96.9% | 1,572,864 | 0 | 0 / 0 / 0 / 0 |
| multi | 25000 | 9.263 | 0.269 (0.269-0.360) | 97.1% | 3,145,728 | 0 | 0 / 0 / 0 / 0 |
| multi | 50000 | 18.846 | 0.770 (0.642-0.791) | 95.9% | 6,291,456 | 0 | 0 / 0 / 0 / 0 |

Remaining disabled tick time is the unchanged per-tick activation scan over capacity plus runtime bookkeeping; steady reallocations are 0 and setup retains the existing growth (1/2 reallocations per layer). Steady clean counters report `dirty_entities=0`, `transforms_written=0`, `multi_mesh_uploads=0`, `aabb_updates=0`, `buffer_upload_bytes=0`, `visibility_writes/changes=0`, `slots_scanned=0`, while `far_entities` remains the band membership count and `far_layers_total` remains configured layers.

### 6.2 50k single/multi scenario breakdown (headless, proxy)

| Scenario | Arch | Moving far | Disabled tick ms (range) | Profiled total ms | Collect ms | Transform+bounds ms | Upload ms | Dirty med/max | Layers med/max | Uploads med/max | AABB max | Upload bytes med/max | Slots scanned max | Realloc max |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| frozen_far | single | 0 | 0.652 (0.621-0.790) | 0.652 | 0.000 | 0.000 | 0.000 | 0/0 | 0/0 | 0/0 | 0 | 0/0 | 0 | 0 |
| frozen_far | multi | 0 | 0.770 (0.642-0.791) | 0.680 | 0.000 | 0.000 | 0.000 | 0/0 | 0/0 | 0/0 | 0 | 0/0 | 0 | 0 |
| frozen_far_sparse | single | 500 | 1.750 (1.693-1.983) | 1.772 | 0.084 | 0.095 | 0.869 | 500/500 | 1/1 | 1/1 | 1 | 3,145,728/3,145,728 | 0 | 0 |
| frozen_far_sparse | multi | 500 | 2.653 (2.501-3.202) | 2.599 | 0.084 | 0.131 | 1.624 | 500/500 | 2/2 | 2/2 | 2 | 6,291,456/6,291,456 | 0 | 0 |
| frozen_far_moving | single | 50000 | 11.598 (11.543-13.953) | 12.203 | 1.336 | 8.706 | 0.801 | 50000/50000 | 1/1 | 1/1 | 1 | 3,145,728/3,145,728 | 0 | 0 |
| frozen_far_moving | multi | 50000 | 14.732 (14.715-31.710) | 15.968 | 1.333 | 11.614 | 1.577 | 50000/50000 | 2/2 | 2/2 | 2 | 6,291,456/6,291,456 | 0 | 0 |
| mixed | single | 0 | 3.584 (3.569-4.133) | 3.627 | 0.000 | 0.000 | 0.000 | 0/0 | 0/0 | 0/0 | 0 | 0/0 | 0 | 0 |
| mixed | multi | 0 | 3.202 (3.182-3.804) | 3.262 | 0.000 | 0.000 | 0.000 | 0/0 | 0/0 | 0/0 | 0 | 0/0 | 0 | 0 |
| mixed_sparse | single | 284 | 4.097 (4.076-4.827) | 4.171 | 0.046 | 0.067 | 0.406 | 284/284 | 1/1 | 1/1 | 0 | 1,572,864/1,572,864 | 0 | 0 |
| mixed_sparse | multi | 284 | 4.269 (4.164-5.013) | 4.216 | 0.046 | 0.091 | 0.811 | 284/284 | 2/2 | 2/2 | 0 | 3,145,728/3,145,728 | 0 | 0 |
| mixed_moving | single | 28308 | 10.713 (10.626-12.993) | 11.092 | 1.209 | 5.117 | 0.380 | 28308/28308 | 1/1 | 1/1 | 0 | 1,572,864/1,572,864 | 0 | 0 |
| mixed_moving | multi | 28308 | 12.098 (12.094-14.757) | 12.819 | 1.175 | 6.778 | 0.761 | 28308/28308 | 2/2 | 2/2 | 0 | 3,145,728/3,145,728 | 0 | 0 |
| transitions | single | 0 | 0.643 (0.633-0.787) | 0.696 | 0.000 | 0.000 | 0.000 | 0/50000 | 0/1 | 0/1 | 1 | 0/3,145,728 | 65536 | 0 |
| transitions | multi | 0 | 0.686 (0.669-0.791) | 0.733 | 0.000 | 0.000 | 0.000 | 0/50000 | 0/2 | 0/2 | 2 | 0/6,291,456 | 65536 | 0 |

Interpretation: clean ticks zero all far work; sparse movement scales transform/bounds work with dirty members (~0.07-0.13 ms at 50k) but pays one full-buffer upload and fixed per-layer work (upload bytes unchanged by sparse percentage). All-moving avoids full-capacity scan and reuses root transforms in multi (11.6 vs 8.7 ms transform+bounds single/multi? Note multi adds two layers at 50k; baseline full multi was ~18.8 ms disabled) while still uploading full buffers and expanding bounds every tick for the outward frozen-far path. `mixed` static clean far counters are zero; remaining tick time is activation/detection lifecycle work (~3.2-3.6 ms). `mixed_moving` motion stays inside the retained conservative hull, so AABB updates remain 0 (exact shrink not needed); `frozen_far_sparse` AABB updates occur only for selected members that cross existing bounds. Transitions show clean median rows and periodic full-rebuild max rows (600 ticks not reached in 120 steady ticks; reallocations 0 after setup).

## 7. Rendered Forward+ proxy results

These results are rendered measurements from the `template_debug` extension build on the official Godot 4.7.2-stable console runtime (Windows 10.0.19045, AMD A9-9420 / AMD Radeon R5 M330, Forward+ Vulkan 1.2.170, 1280x720, proxy far geometry). Frame times include GPU/host-load effects, are not pure CPU measurements, and are not comparable to headless tick timings.

Full 42-cell tables (frame mean/p50/p95/p99/max, ranges, FPS, 1% low FPS, CPU mean/render/sim, GPU, registration/setup, counts, memory) are in [`rendered-forward-plus-proxy-summary.md`](evidence/2026-12-19-far-band-dirty/rendered-forward-plus-proxy-summary.md) / [`.json`](evidence/2026-12-19-far-band-dirty/rendered-forward-plus-proxy-summary.json). Raw runs: [`frozen`](evidence/2026-12-19-far-band-dirty/rendered_forward_plus_proxy/frozen/raw-output.txt), [`mixed`](evidence/2026-12-19-far-band-dirty/rendered_forward_plus_proxy/mixed/raw-output.txt), [`mixed_motion`](evidence/2026-12-19-far-band-dirty/rendered_forward_plus_proxy/mixed_motion/raw-output.txt), [`transitions`](evidence/2026-12-19-far-band-dirty/rendered_forward_plus_proxy/transitions/raw-output.txt). All 42 cells × 2 trials exited 0 with `ok=True`, exact primitive validation, zero invariant errors, and 0 failures.

### 7.1 Historical Phase 2B-2 proxy baseline vs current (Forward+, medians)

All values are rendered frame/CPU/GPU milliseconds on the single Windows 10 / AMD A9-9420 / Radeon R5 M330 host with official Godot 4.7.2-stable and Forward+ Vulkan 1.2.170 using the `template_debug` extension build at 1280x720 with proxy far geometry. Baseline values are from historical Phase 2B-2 [`docs/evidence/2026-12-19-far-visual-proxies/summary.json`](evidence/2026-12-19-far-visual-proxies/summary.json) (`far_geometry=proxy`, 3 trials from an earlier session); current values are from this 2-trial matrix. The current GPU was ~15-23% slower on matched cells (see section 5 caveat), so frame comparisons include host/GPU effects and are secondary to CPU-process/headless tick attribution; frame times are not pure CPU measurements.

| Scenario | Count | Arch | Baseline frame mean ms | Current frame mean ms [range] | Baseline CPU process ms | Current CPU process ms [range] | Baseline GPU mean ms | Current GPU mean ms [range] |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| frozen_far | 10000 | single | 8.09 | 8.02 [8.01-8.03] | 1.12 | 0.11 [0.10-0.11] | 5.55 | 5.55 [5.55-5.55] |
| frozen_far | 10000 | multi | 8.35 | 8.01 [8.00-8.01] | 2.08 | 0.16 [0.16-0.17] | 5.50 | 5.50 [5.50-5.50] |
| frozen_far | 25000 | single | 14.47 | 15.72 [15.57-15.86] | 4.39 | 0.52 [0.52-0.52] | 11.69 | 13.12 [12.99-13.26] |
| frozen_far | 25000 | multi | 17.45 | 15.57 [15.56-15.57] | 9.66 | 0.49 [0.49-0.50] | 11.66 | 12.99 [12.99-12.99] |
| frozen_far | 50000 | single | 25.41 | 27.93 [27.92-27.94] | 15.00 | 1.52 [1.47-1.57] | 21.79 | 25.33 [25.33-25.33] |
| frozen_far | 50000 | multi | 146.76 | 27.57 [27.57-27.57] | 142.01 | 1.42 [1.42-1.42] | 21.96 | 24.93 [24.91-24.95] |
| mixed | 10000 | single | 16.66 | 18.71 [18.66-18.75] | 1.96 | 0.89 [0.89-0.89] | 13.98 | 16.13 [16.08-16.19] |
| mixed | 10000 | multi | 16.58 | 18.62 [18.59-18.65] | 2.89 | 0.82 [0.81-0.83] | 13.78 | 16.05 [16.02-16.07] |
| mixed | 25000 | single | 36.68 | 43.23 [43.17-43.30] | 10.40 | 4.28 [4.22-4.34] | 33.55 | 40.59 [40.45-40.72] |
| mixed | 25000 | multi | 36.74 | 42.82 [42.79-42.86] | 15.50 | 3.68 [3.66-3.69] | 33.13 | 40.03 [40.02-40.04] |
| mixed | 50000 | single | 69.93 | 82.51 [82.34-82.67] | 39.02 | 14.92 [14.82-15.03] | 64.56 | 79.14 [78.98-79.29] |
| mixed | 50000 | multi | 83.01 | 81.53 [81.50-81.55] | 66.93 | 13.36 [13.27-13.45] | 63.96 | 77.94 [77.89-77.98] |

CPU process reductions vs historical proxy baseline: frozen-far 90% (10k single) to 99% (50k multi); mixed 55-80%. The mixed frame means are higher despite lower CPU because the current host's GPU was ~15-23% slower on those cells; the 50k multi frozen-far historical 146.76 ms frame was CPU-bound at 142 ms process, while now frame mean is GPU-bound ~27.6 ms at 1.42 ms CPU process.

### 7.2 Current 50k Forward+ proxy cells (all metrics compact view)

Same rendered host/runtime/build/workload as section 7.1 (Windows 10, AMD A9-9420 / Radeon R5 M330, official Godot 4.7.2-stable, `template_debug` extension build, Forward+ Vulkan 1.2.170, 1280x720, proxy far geometry). All cells shown are proxy geometry; counts validate exact primitives (4,000,000 single / 4,100,000 multi frozen-far; active mixed primitives in summary), draws are 1 and 3 for frozen/transition single/multi (3 and 9 for mixed because active source nodes add draws), and every cell passed proxy layer mesh/surface/primitive verification. Static/video memory deltas are relative to before-world snapshots; full 10k/25k values and p50/p95/p99/max are in the linked summary.

| Scenario | Arch | Frame mean ms [trial range] | p95 ms | p99 ms | Frame max ms | CPU process ms | Sim CPU ms | GPU mean ms | Samples | Draws | Primitives | Static delta MB | Video delta MB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| frozen_far | single | 27.93 [27.92-27.94] | 28.59 | 28.80 | 35.15 | 1.52 | 1.40 | 25.33 | 108 | 1 | 4,000,000 | 16.7 | 31.3 |
| frozen_far | multi | 27.57 [27.57-27.57] | 28.33 | 28.47 | 35.82 | 1.42 | 1.31 | 24.93 | 109 | 3 | 4,100,000 | 28.6 | 37.0 |
| frozen_far_sparse | single | 28.80 [28.77-28.84] | 29.71 | 29.90 | 39.11 | 3.05 | 2.92 | 25.27 | 105 | 1 | 4,000,000 | 16.7 | 34.5 |
| frozen_far_sparse | multi | 29.66 [29.65-29.67] | 30.38 | 33.55 | 43.51 | 4.52 | 4.38 | 24.99 | 102 | 3 | 4,100,000 | 28.6 | 43.5 |
| frozen_far_moving | single | 29.55 [29.45-29.64] | 29.93 | 46.70 | 76.28 | 19.55 | 19.41 | 25.56 | 102 | 1 | 4,000,000 | 16.7 | 37.5 |
| frozen_far_moving | multi | 33.24 [32.75-33.73] | 47.32 | 88.53 | 88.53 | 28.84 | 28.68 | 25.06 | 90 | 3 | 4,100,000 | 28.6 | 55.5 |
| mixed | single | 82.51 [82.34-82.67] | 87.21 | 113.75 | 113.75 | 14.92 | 14.78 | 79.14 | 37 | 3 | 17,145,792 | 29.7 | 28.3 |
| mixed | multi | 81.53 [81.50-81.55] | 82.52 | 117.74 | 117.74 | 13.36 | 13.22 | 77.94 | 37 | 9 | 17,216,500 | 82.4 | 35.2 |
| mixed_sparse | single | 84.19 [83.89-84.49] | 94.99 | 118.58 | 118.58 | 18.68 | 18.52 | 79.23 | 36 | 3 | 17,145,792 | 29.7 | 35.3 |
| mixed_sparse | multi | 86.05 [84.98-87.13] | 85.92 | 183.79 | 183.79 | 23.73 | 23.55 | 78.06 | 35 | 9 | 17,216,500 | 82.4 | 49.2 |
| mixed_moving | single | 85.27 [85.10-85.43] | 86.39 | 162.95 | 162.95 | 48.21 | 48.05 | 79.09 | 36 | 3 | 17,145,792 | 29.7 | 37.5 |
| mixed_moving | multi | 87.51 [86.39-88.63] | 95.81 | 188.81 | 188.81 | 58.46 | 58.30 | 77.94 | 34 | 9 | 17,216,500 | 82.4 | 53.7 |
| transitions | single | 29.17 [29.05-29.28] | 30.17 | 31.78 | 58.93 | 3.08 | 2.93 | 26.35 | 103 | 1 | 4,000,000 | 16.7 | 31.5 |
| transitions | multi | 29.45 [29.44-29.46] | 40.79 | 45.83 | 78.32 | 3.77 | 3.65 | 25.75 | 102 | 3 | 4,100,000 | 28.6 | 37.5 |

Observations: at 50k frozen-far static clean ticks, CPU process is ~1.4-1.5 ms and frame time is GPU-bound (~25-28 ms); sparse 1% adds ~1.5-3.1 ms/frame CPU because a full 3.1/6.3 MB buffer upload per affected layer still happens on each tick; all-moving adds ~18-27 ms/frame CPU at 50k (shared root transforms help multi, but every member is rewritten and uploaded full buffer); transitions add ~1.7 ms average CPU across clean ticks plus periodic full-rebuild spikes; mixed static far path is clean but active source nodes dominate GPU/CPU frame time.

### 7.3 Bounded 100k Forward+ proxy run

Same rendered host/runtime/`template_debug` build/backend as sections 7.1-7.2. All 6 cells passed exact validation/primitive checks and exited 0; one trial per cell due bounded stability probe. Summary: [`rendered-100k-forward-plus-proxy-summary.md`](evidence/2026-12-19-far-band-dirty/rendered-100k-forward-plus-proxy-summary.md) / [`.json`](evidence/2026-12-19-far-band-dirty/rendered-100k-forward-plus-proxy-summary.json); raw [`rendered_100k_forward_plus_proxy/`](evidence/2026-12-19-far-band-dirty/rendered_100k_forward_plus_proxy/run-set.json).

| Scenario | Arch | Samples | Frame mean ms | CPU process ms | GPU mean ms | Notes |
|---|---|---:|---:|---:|---:|---|
| frozen_far | single | 39 | 51.83 | 4.47 | 49.04 | Stable, GPU/FPS bound |
| frozen_far | multi | 40 | 50.94 | 4.41 | 48.11 | Stable, GPU/FPS bound |
| frozen_far_sparse | single | 36 | 55.73 | 11.01 | 48.71 | Stable, full-buffer upload adds CPU |
| frozen_far_sparse | multi | 34 | 59.27 | 17.82 | 47.54 | Stable, full-buffer upload adds CPU |
| frozen_far_moving | single | 11 | 182.25 | 174.30 | 43.78 | Stable functional pass but sample-limited/overloaded: driver reached 4 ticks/frame cap; not a steady 30 Hz result |
| frozen_far_moving | multi | 9 | 227.50 | 216.89 | 45.74 | Same overload/sample caveat; 9 samples, 1 trial |

CPU process ms in this table is the raw summary's `cpu_process_mean_ms` (not CPU frame-time mean, which includes render submission); the historical raw benchmark summary is unchanged. No TDR/driver failure occurred. The moving 100k cells are reported honestly as bounded functional checks with insufficient samples for distribution reliability, not as stable frame-time targets.

### 7.4 Mobile and Compatibility 10k proxy cross-checks

On the same Windows 10 / AMD A9-9420 / Radeon R5 M330 host with official Godot 4.7.2-stable and the `template_debug` extension build, 14 cells each backend (all 7 scenarios, single/multi, 1 trial/cell), 0 failures, exact primitive validation, sample counts/ranges in summaries. Mobile frames roughly match Forward+ at 10k while FPS is higher due lower render overhead (e.g. frozen_far single 5.98 ms frame / GPU 3.54 ms, sparse 6.12 ms, moving 6.10 ms, mixed 12.66 ms, transitions 6.09 ms; multi 6.21/6.45/6.54/13.10/6.39 ms). Compatibility reports GPU as unavailable (JSON null, never 0) and shows expected OpenGL overhead (frozen_far single 6.83 ms, multi 6.72 ms; moving single 7.43 ms, multi 7.94 ms; mixed single 16.52 ms, multi 24.65 ms; transitions single 6.97 ms, multi 6.85 ms). Evidence: [`rendered-mobile-10k-proxy-summary.md`](evidence/2026-12-19-far-band-dirty/rendered-mobile-10k-proxy-summary.md)/[`.json`](evidence/2026-12-19-far-band-dirty/rendered-mobile-10k-proxy-summary.json), [`rendered-gl-compatibility-10k-proxy-summary.md`](evidence/2026-12-19-far-band-dirty/rendered-gl-compatibility-10k-proxy-summary.md)/[`.json`](evidence/2026-12-19-far-band-dirty/rendered-gl-compatibility-10k-proxy-summary.json), raw logs in `rendered_mobile_10k_proxy/` and `rendered_gl_compatibility_10k_proxy/`.

## 8. Remaining limitations and follow-ups

- **No partial GPU upload:** every dirty layer still calls full padded-buffer `set_buffer`; sparse movement is bounded by full-buffer upload and per-layer call cost at large counts. A future microbenchmark of per-instance updates or renderer range updates would require separate review; none was added here.
- **Conservative bounds:** incremental bounds never shrink; exact recompute happens only through full rebuild (periodic 600 updates or 2x diagonal growth). This trades occasional full rebuild cost for avoiding per-tick exact union work.
- **Active entities:** far visuals intentionally do not track active nodes; active teleport/restore/signal changes are reflected on deactivation write-back. Arbitrary runtime movement of a frozen slot must go through manager APIs (velocity/load/deactivation) as documented; direct engine-state edits are not observed.
- **Benchmark coverage:** headless profiling and rendered results above are `template_debug` extension-build measurements on one constrained laptop host, not release or universal hardware claims. Rendered primary matrix is Forward+ proxy at 10k/25k/50k with 2 trials/cell; historical source-vs-proxy baseline is cited rather than re-running the full source matrix. 100k is a bounded proxy stability check only; moving 100k cells are overloaded/sample-limited. Headless profile trial 1 had host spikes; rendered GPU timings differ from historical baseline due host load and current GPU was ~15-23% slower on matched cells. Compatibility lacks GPU timers. At the time of the initial benchmark pass CI/MSVC/CMake jobs were pending review/push; later CI runs for `de8bbdd`, `d99f0ce` and `d4bb819` completed green (sections 10.8/11.8), while merge and release remain unauthorized.
- **External far-layer mutation and reparenting contract:** the clean fast path recovers supported external layer-node deletion (free/queue-free) and direct local visibility toggles, but does not detect or repair external reparenting/detaching of a live layer node and does not promise to repair arbitrary external modifications to retained MultiMesh internals (buffer contents, `visible_instance_count`, custom AABB, or node MultiMesh/mesh/material assignment) between rebuilds; see section 3. The clean validation checks stored `ObjectID`/queued state/local `is_visible()`/bounds/capacity, not parent or tree visibility; a reparented or detached live node is not reattached, and a full rebuild updates the same node rather than creating or reparenting a replacement. Retained buffer contents/visible count/custom AABB are refreshed by a later full rebuild triggered through supported invalidation (focus/radius/load/structural transitions/membership crossings), and an incremental upload affecting that layer also writes the retained full CPU buffer (plus guarded custom AABB when retained bounds changed); node MultiMesh/mesh/material replacements or authored scene/proxy changes require a fresh archetype name/world or manager -- same-archetype re-registration is a no-op and does not resync.
- **Post-integration mutation lifecycle:** tracked FROZEN moving slots whose velocity is cleared during callbacks/signals after integration are consumed once as transform-dirty in that tick (or pruned by the full rebuild) before retirement, so pending updates are not lost while clean ticks remain zero-work; see section 9.

## 9. Post-audit mandatory fixes (2026-12-19 follow-up)

An independent read-only audit of commit `6bc0715` found two correctness defects and two report inaccuracies. Fix commit `ff36652` and this documentation follow-up address them; no public method/property/signal, save format, Rust FFI, proxy/material behavior, benchmark scenario, or raw benchmark evidence was changed.

### 9.1 Fix 1 — post-integration `pool_exhausted` stale transform

- **Root cause:** `run_tick()` integrates frozen positions first, then runs the activation pass. `pool_exhausted` is emitted during that pass without necessarily any successful activation/deactivation, so a `pool_exhausted` handler clearing a moving frozen far member's velocity via `set_entity_velocity(..., 0)` called `refresh_slot_moving()`, which removed the slot from `moving_slots_`. The later incremental `update_far_visuals()` saw no dirty moving slots and returned through the clean fast path, leaving the far MultiMesh instance at its pre-integration transform while the simulation position had advanced; because velocity was now zero, subsequent clean ticks never repaired it.
- **Fix:** `integration_completed_` marks the post-integration window of a tick. While it is true, `refresh_slot_moving()` defers retiring an already-tracked FROZEN slot instead of clearing it immediately; `moving_retirement_pending_` records the need for cleanup. `update_far_visuals()` treats a tracked FROZEN slot with zero velocity as moved once: it validates/collects its dense membership and transform as dirty, then retires it from the moving list during compaction. The full-rebuild path and hide/disabled paths prune deferred retirements with `prune_moving_slots()` and clear the pending flag. This preserves incremental updates and normal zero-work clean ticks without forcing all entities dirty; only the affected tracked slot is consumed for the mutation tick.
- **Regression coverage:** T28 creates exhausted-pool activation with moving frozen far members, clears one velocity from the `pool_exhausted` handler, and verifies (a) the target tick has `slots_scanned=0`, `dirty_entities=3`, `transforms_written=3`, one full-buffer upload, the moved transform in the MultiMesh buffer, and updated AABB; (b) the next tick updates only retained moving members; (c) later clean ticks have zero far work.

### 9.2 Fix 2 — moving-list compaction inverse indices and defensive swap-remove

- **Root cause:** the incremental scan's compaction loop wrote retained slots to lower vector positions without updating `moving_slot_index_` for shifted entries. A later `clear_moving_slot()` could use a stale index, perform an out-of-bounds write, corrupt `moving_slots_`, or remove the wrong slot. `clear_moving_slot()` also trusted the inverse index without checking bounds/match.
- **Fix:** retained slots now update `moving_slot_index_[index] = write_pos` whenever compaction shifts them (zero-velocity or defensive non-frozen entries retired). `clear_moving_slot()` checks `pos < moving_slots_.size()` and `moving_slots_[pos] == p_index` before swap-remove, updates the swapped last entry's inverse index, pops only on a match, and clears the removed slot's sentinel; mismatches safely clear only the mapping. `prune_moving_slots()` applies the same bounds/mapping maintenance on full rebuilds. `validate_moving_slot_invariant()` is debug-asserted after compaction, after a prune that changes the list, and after runtime tracking resets; it checks vector/inverse consistency, frozen state, non-zero velocity and positive-index count conservation.
- **Regression coverage:** T28 exercises a zero-velocity entry alongside multiple retained moving entries (compaction with shifts), removal of the compacted middle entry outside a tick (updated inverse index used by swap-remove), despawn/slot-reuse/full rebuild across the recycled slot, repeated removals of the remaining moving slots, and a final cut clean tick with zero far work.

### 9.3 Documentation corrections and verification

- Corrected section 7.3's 100k table to use actual `cpu_process_ms` values from the unchanged raw summary: frozen-far single 4.47, multi 4.41; sparse single 11.01, multi 17.82; all-moving single 174.30, multi 216.89 ms. Raw benchmark evidence was not edited.
- Corrected section 5's host-spike example to the actual trial-1 figures: moving 50k single mean 35.58 / max 136.38 ms, moving 50k multi mean 42.36 / max 143.3 ms (clean trials ~11.8/~14.9 ms).
- Added the external-MultiMesh-mutation contract to sections 3/8 and `docs/architecture.md`/`docs/api.md`.
- **Post-fix verification (`ff36652`):**
  - Headless: Godot 4.7.2 cpp **246/246 PASS**, Godot 4.7.2 hybrid **246/246 PASS**, Godot 4.6 cpp **246/246 PASS**, Godot 4.8 cpp **246/246 PASS**; logs in [`post-audit-fixes/`](evidence/2026-12-19-far-band-dirty/post-audit-fixes/).
  - Determinism: cpp and hybrid both hash `-5838515512877347396`.
  - Parity: dirty/motion parity 3/3 on Forward+/Mobile/Compatibility and Forward+ 4.6/4.8; proxy parity 7/7 and source parity 4/4 on all three backends; all PASS, logs in `post-audit-fixes/`.
  - Clean-tick zero-work behavior preserved: new clean-tick regression asserts `slots_scanned=0`, `dirty_entities=0`, `transforms_written=0`, `multi_mesh_uploads=0`, `aabb_updates=0`, `visibility_writes=0`; existing static clean profile/T26/T28 checks remain green.

## 10. Independent review follow-up (2026-12-19)

The review requested changes after `de8bbdd`. Local code commit **`48868d9`** resolves findings 1, 2 and 6 with focused tests; benchmark commit **`6a3df4f`** adds the continuous-focus scenario; documentation/evidence commit **`d99f0ce`** records the review responses. These commits, together with later `7756f4f`, `963bf4f` and `d4bb819`, are pushed on branch `phase2b-3-far-band-dirty` (remote head `d4bb819`); PR #6 remains open and release remains blocked. No spatial chunking, multithreading, renderer replacement, new public method/property/signal, Rust FFI, save-format, proxy/material or focus-invalidation architecture changes were made; the Phase 2B-3 script-visible surface change remains the additive `get_stage_profile()` Dictionary keys documented in section 1.

### 10.1 Finding 1 - visibility source of truth and load/clear reset

- **Fix:** `reset_far_runtime_tracking()` now inspects actual far-layer nodes, hides any visible layer (including one re-shown by a lifecycle reset hook after `clear_world()`'s initial `hide_far_visuals()`), and computes `far_visuals_hidden_` from real node visibility. `set_far_layer_visibility()` skips redundant `set_visible()` calls when a layer is already in the desired state, so `visibility_writes` and `visibility_changes` now both count actual state changes. `hide_far_visuals_if_needed()` treats real layer-node visibility as the source of truth: when the cached flag says hidden it performs an O(layers) read-only visibility inspection, reconciles any stale visible layer through `hide_far_visuals()`, and otherwise does bookkeeping with no full-capacity scan, transform writes, uploads, AABB changes or visibility writes. Clean focus-resolved ticks stay on the existing zero-work fast path after their O(archetypes + layers) read-only validation.
- **Regression:** T28 adds a realistic load/clear probe. An active entity uses the lifecycle-probe script with the new opt-in `reveal_far_visuals_on_reset` property (`demo/test/far_visibility_probe.tscn` + `lifecycle_probe.gd`); its `_bubble_lod_reset_state()` re-shows the far layer while `load_world()` is clearing the old world. The regression asserts the layer is hidden immediately after load (runtime reset reconciled it), then externally re-shows the layer and asserts a no-resolvable-focus tick hides it once (`visibility_writes=1`, `visibility_changes=1`, `slots_scanned=0`), and a second no-focus tick performs zero writes and zero scans while the layer stays hidden. Existing clean-tick zero-work assertions in T26/T28 remain green.
- **Original failure:** against the untouched `de8bbdd` DLL, three new T28 checks fail (visibility/reset, NaN membership and NaN focus), while all 246 prior checks still pass. Log: [`tests-original-de8bbdd-expected-failures.txt`](evidence/2026-12-19-far-band-review/tests-original-de8bbdd-expected-failures.txt). The same suite passes **249/249** on the fixed build.

### 10.2 Finding 2 - incremental defensive invalidation fallback

- **Determination:** the existing incremental checks (dense mapping ownership/state/archetype, layer instance/deletion/MultiMesh/bounds/capacity/buffer) are not reachable through the single-threaded public API when maintained invariants hold: structural layer faults are caught by the structural validation before the moving scan, all entity/slot/velocity/load/clear paths invalidate full state or refresh moving tracking, and no script callbacks or signals run between incremental validation and buffer mutation. They remain defensive against future internal paths or corruption.
- **Chosen behavior:** rather than returning early and dropping the tick, every dirty archetype/layer is now preflighted before any buffer, bounds or profiling-counter mutation. On a defensive mismatch the code calls `invalidate_far_full()`, clears dirty lists, and falls through to the full rebuild in the **same** `update_far_visuals()` call. Because nothing was written and no upload occurred during preflight, there are no partial writes, inconsistent counters or duplicate uploads; the full rebuild resets/repopulates membership and counters normally. This behavior and the unreachability argument are documented in `docs/architecture.md`.

### 10.3 Finding 3 - re-registration and supported invalidation mechanisms

- **Correction:** ordinary same-archetype re-registration is an idempotent no-op (same scene and normalized proxy configuration) or rejected unchanged (different scene/configuration). It does **not** rebuild or resynchronize far visuals. `docs/api.md`, `docs/architecture.md` and this report now state that accurately; removed the "reload/re-registration to resynchronize" claim.
- **Verified supported invalidation mechanisms:** focus change (player path or debug focus), far-visual/activate radius setters, spawn/despawn, activation/deactivation/unsynced transitions, registering a new archetype name, `load_world()`/clear, external far-layer node deletion/recreation/hiding on the next tick, moving membership band entry/exit, the conservative-bounds refresh (600 updates or 2x diagonal growth), and defensive incremental invalidation. A later full rebuild overwrites retained buffer contents, `visible_instance_count` and custom AABB. Replacing retained layer-node MultiMesh/mesh/material resources or changing authored scene/proxy configuration requires a new archetype/world or fresh manager; no new public resync API was added (none proposed in this pass).

### 10.4 Finding 4 - `docs/api.md` stale every-tick paragraph

- Replaced the paragraph claiming frozen entities are written and uploaded every tick with the accurate clean-tick / membership-stable dirty-update / full-rebuild description, matching `docs/architecture.md` and profiling counters. Added the visibility source-of-truth, non-finite behavior and supported-invalidation/resync contract there as well; nearby contradictions were removed.

### 10.5 Finding 5 - `DEV_ASSERT` / `DEBUG_ENABLED` / `DEV_ENABLED` verification

- **Exact definitions/config:**
  - `godot-cpp/include/godot_cpp/core/error_macros.hpp:784-794`: `DEV_ASSERT(m_cond)` is the active error/trap macro under `#ifdef DEBUG_ENABLED`; otherwise it is an empty macro.
  - `godot-cpp/tools/godotcpp.py:458,493-501`: `env.debug_features = env["target"] in ["editor", "template_debug"]` adds `DEBUG_ENABLED`; `dev_build` (default false) adds `DEV_ENABLED` separately, and `NDEBUG` is added when not a dev build. Thus `DEV_ASSERT` is controlled by `DEBUG_ENABLED`, not by `DEV_ENABLED` or `NDEBUG`.
  - `godot-cpp/cmake/godotcpp.cmake:123-126,362` defines default `GODOTCPP_TARGET=template_debug` and `DEBUG_FEATURES` for any target except `template_release`; `godot-cpp/cmake/common_compiler_flags.cmake:159-167` exposes `$<${DEBUG_FEATURES}:DEBUG_ENABLED>` publicly.
  - `.github/workflows/ci.yml:28-32,118-120` builds Linux/Windows/macOS/Android with `target=template_debug` (Web is the deliberate `template_release` exception); MSVC job line 282 uses `target=template_debug`; CMake job line 492 configures the default `template_debug` target (only `CMAKE_BUILD_TYPE=Release` changes CMake/NDEBUG, not `GODOTCPP_TARGET`).
  - Local SCons `verbose=yes` dry-run produced the exact compile command: `g++ ... -DWINDOWS_ENABLED -DTHREADS_ENABLED -DDEBUG_ENABLED -DNDEBUG -DGDEXTENSION ...`; hybrid adds `-DBUBBLE_LOD_ACTIVE_PROFILE=2`. `DEV_ENABLED` is absent.
- **Conclusion:** `DEV_ASSERT` executes in the CI/local `template_debug` C++/hybrid test builds, including the membership/moving invariants; the web release build deliberately excludes debug assertions. No CI configuration change or added compile assertion mechanism was needed. Static macro/config evidence was verified; local suites ran under these `template_debug` flags with assertions active and passed. Full excerpts and CI line references: [`dev-assert-ci-evidence.md`](evidence/2026-12-19-far-band-review/dev-assert-ci-evidence.md).

### 10.6 Finding 6 - non-finite position/yaw/focus consistency

- **Fix:** added shared `far_band_contains()` positive finite predicate (requires finite slot yaw, finite squared distance, and `activate_sq < dist_sq <= far_sq`) and used it in the normal/profiling full-rebuild collection paths, incremental moving-slot scan, and debug dense-membership invariant validation. Non-finite focus is treated as unresolvable by `resolve_focus()` (validated with `is_finite_vector()`), so far visuals hide once and activation/deactivation transitions are skipped without an always-unequal NaN focus comparison causing full rebuilds. Non-finite frozen positions are never activated; non-finite active positions deactivate on the next tick. Finite positions/yaws retain old behavior.
- **Regression:** T28 spawns a finite far member plus NaN-position, NaN-yaw and NaN-velocity members. It asserts the first full rebuild includes only the finite member (`far_entities=1`), buffer floats are all finite, the next clean tick has zero scans/transforms/uploads/AABB updates, a later finite movement uses incremental updates with `slots_scanned=0`, NaN focus hides the layer once with zero scans/rebuild loop and the second NaN-focus tick has zero visibility writes/scans, and restoring finite focus rebuilds the finite member. This check fails against `de8bbdd` and passes after the fix. The retained non-finite test inputs are NaN; +/-Infinity follows the same `std::isfinite` code paths but is not separately tested. The NaN-yaw slot in this test is outside the activation radius and is not an activation test.

### 10.7 Continuous-focus benchmark versus baseline `c8aa082` (initial `template_debug` extension build)

- **Scenario:** committed `demo/test/benchmark_continuous_focus.gd` (summary tool `tools/summarize_continuous_focus.py`). A constant far population sits on a 300-340 m ring around the focus; each tick moves focus along a deterministic 20 m circle (`FOCUS_PHASE_STEP=0.017`), so focus changes every tick. This intentionally exercises the continuous-focus path where Phase 2B-3 invalidates and takes the full-rebuild fallback every tick; focus invalidation architecture is unchanged.
- **Workload/method:** headless Godot 4.7.2-stable editor console, count 10,000 and 50,000, single/multi, 3 independent fresh-process trials per cell, baseline `c8aa082` vs current `6a3df4f` alternating order to reduce drift; extension builds were `template_debug` (`-O2 -DDEBUG_ENABLED`). 20 warmup ticks; 200 measured ticks with stage profiling disabled for normal tick timings; separate 120-tick profiling window for counters. Host: Windows 10.0.19045, AMD A9-9420 Radeon R5 5 Compute Cores 2C+3G (2 logical CPUs), headless; 8GB physical reported. Raw logs/JSON/summary: [`continuous-focus/`](evidence/2026-12-19-far-band-review/continuous-focus/) (`summary.md`, `summary.json`, 24 trial logs). These are debug-build measurements only; release-build continuous-focus results are reported separately in section 11.1.
- **Tick times (aggregated 600 samples per cell across 3 trials; nearest-rank p50/p95/p99; milliseconds):**

| Count | Archetype | Label | Mean | p50 | p95 | p99 | Baseline -> current mean delta |
|---:|---|---|---:|---:|---:|---:|---:|
| 10,000 | single | baseline `c8aa082` | 1.490 | 1.456 | 1.630 | 1.744 | - |
| 10,000 | single | current `6a3df4f` | 1.750 | 1.692 | 1.949 | 2.457 | +17.45% |
| 10,000 | multi | baseline `c8aa082` | 3.004 | 2.903 | 3.216 | 3.730 | - |
| 10,000 | multi | current `6a3df4f` | 3.262 | 3.167 | 3.675 | 4.305 | +8.56% |
| 50,000 | single | baseline `c8aa082` | 7.675 | 7.484 | 8.354 | 10.047 | - |
| 50,000 | single | current `6a3df4f` | 8.846 | 8.731 | 9.539 | 10.579 | +15.26% |
| 50,000 | multi | baseline `c8aa082` | 14.549 | 14.402 | 15.540 | 16.685 | - |
| 50,000 | multi | current `6a3df4f` | 16.030 | 15.865 | 17.098 | 18.208 | +10.18% |

- **Counters (per tick average; total over 360 counter ticks = 3 trials x 120 in each cell):** all cells had **360/360 full rebuilds** (`0` clean, `0` incremental) on both labels, and identical workload counters: 10k slots scanned 16,384; 10k dirty entities/far entities 10,000; 10k transform writes 10,000 single / 20,000 multi; uploads 1/2; upload bytes 786,432 / 1,572,864; AABB updates 1/2. 50k: slots scanned 65,536; dirty/far entities 50,000; transform writes 50,000 single / 100,000 multi; uploads 1/2; upload bytes 3,145,728 / 6,291,456; AABB updates 1/2. Baseline values are derived from its per-tick `far_entities`/`far_layers` and simulator capacity schedule (baseline predates detailed counters); current values are measured counters and matched the derived expectations exactly. JSON contains totals, per-tick values, environment metadata and raw tick samples.
- **Interpretation (debug-build data):** continuous focus forces the full-rebuild fallback on every tick by design, so clean/dirty savings are unavailable; current is 8.56-17.45% slower on mean tick time in this worst-case path on this host (absolute debug-build overhead approximately 0.25-1.5 ms/tick across 10k-50k: +0.260, +0.257, +1.171 and +1.481 ms for 10k single/multi and 50k single/multi respectively), consistent with extra dense-index reset/finite membership checks and defensive preflight bookkeeping in the full path. No focus invalidation architecture was changed. Historical host outliers affected individual max values (e.g., baseline 10k multi max 30.120 ms, baseline 50k single max 25.483 ms); p50/p95/p99 are robust to those rare spikes. This benchmark complements, and does not replace, the clean/dirty benchmarks in sections 6-7.

### 10.8 First review-follow-up verification (`d99f0ce`/`48868d9`)

Executed locally on the fixed tree (code `48868d9`, benchmark `6a3df4f`; logs under [`docs/evidence/2026-12-19-far-band-review/`](evidence/2026-12-19-far-band-review/)). Builds used the exact SCons `template_debug` compile commands/flags (`-DDEBUG_ENABLED -DNDEBUG`), MinGW-w64 GCC 16.2.0, cpp and Rust linked hybrid; at that verification point no CI/push had been performed for these local commits, which were later pushed as part of `d4bb819` (CI green, section 11.8). All benchmark numbers in sections 6-7 and 10.7 are debug-build measurements, not release-build results.

| Verification | Result | Evidence |
|---|---|---|
| Headless suite Godot 4.7.2 cpp | **249/249 PASS** (T26 8, T27 38, T28 39; 0 failures) | [`tests-godot-4.7.2-cpp.txt`](evidence/2026-12-19-far-band-review/tests-godot-4.7.2-cpp.txt) |
| Headless suite Godot 4.7.2 hybrid | **249/249 PASS** | [`tests-godot-4.7.2-hybrid.txt`](evidence/2026-12-19-far-band-review/tests-godot-4.7.2-hybrid.txt) |
| Headless suite Godot 4.6 cpp | **249/249 PASS** | [`tests-godot-4.6-cpp.txt`](evidence/2026-12-19-far-band-review/tests-godot-4.6-cpp.txt) |
| Headless suite Godot 4.8 cpp | **249/249 PASS** | [`tests-godot-4.8-cpp.txt`](evidence/2026-12-19-far-band-review/tests-godot-4.8-cpp.txt) |
| Original `de8bbdd` regression check | 246 prior PASS; 3 new T28 checks FAIL (expected) | [`tests-original-de8bbdd-expected-failures.txt`](evidence/2026-12-19-far-band-review/tests-original-de8bbdd-expected-failures.txt) |
| Determinism cpp / hybrid | both hash `-5838515512877347396` | [`determinism-cpp.txt`](evidence/2026-12-19-far-band-review/determinism-cpp.txt), [`determinism-hybrid.txt`](evidence/2026-12-19-far-band-review/determinism-hybrid.txt) |
| Dirty/motion parity (`far_dirty_parity.gd`) Forward+/Mobile/Compatibility + Forward+ 4.6/4.8 | PASS 3/3 each; `xform_err=0.0`, bounds/static/deleted checks true; clean recovery 0 bad pixels; moving bad pixels within 0.4% tolerance | `dirty-parity-*.txt` in evidence directory |
| Proxy parity (`far_proxy_parity.gd`) 7 cases Forward+/Mobile/Compatibility + Forward+ 4.6/4.8 | PASS 7/7 each; 0/921,600 differing pixels; transforms/materials/overlays/bounds/proxy-use true | `proxy-parity-*.txt` in evidence directory |
| Source parity (`rendered_benchmark.gd --verify-only`) 4 cases Forward+/Mobile/Compatibility | PASS 4/4 each; 0/921,600 differing pixels; transforms/bounds/transitions/hidden true | `source-parity-*.txt` in evidence directory |
| Continuous-focus benchmark | 24 processes, 0 validation failures; 3 trials/cell; results in section 10.7 | [`continuous-focus/summary.md`](evidence/2026-12-19-far-band-review/continuous-focus/summary.md), [`summary.json`](evidence/2026-12-19-far-band-review/continuous-focus/summary.json) |
| Original MultiMesh mutation/re-registration contract and macro/CI evidence | Documented sections 5/10.3/10.5; no new resync API or CI config needed | `docs/api.md`, `docs/architecture.md`, this report |

Static analysis checks: `git diff --check` clean; no changes to Rust FFI, save format, public method/property/signal definitions, proxies, or raw historical benchmark evidence. The local follow-up commits were subsequently pushed (remote head `d4bb819`) and CI runs `50525665253` / `50525671297` completed success (14/14 jobs each); merge/release approval and any separate future optimization decision remain open. No spatial chunking or multithreading was started.

## 11. Second independent review follow-up (release validation and clarifications, 2026-12-20)

The second independent review returned **APPROVE WITH NON-BLOCKING COMMENTS**. Its seven comments
(F1-F7) are closed as follows; implementation source behavior was not changed.

### 11.1 F2 - Release-build continuous-focus benchmark (fixed evidence gap)

The initial continuous-focus numbers in section 10.7 were measured with `template_debug`
extension builds (`DEBUG_ENABLED` defined), so the debug-only membership validator was present;
those numbers are preserved above as debug measurements and are not treated as release
performance. The same workload was re-run with release-configured extension builds for both
labels:

- **Builds:** `template_release` flags from SCons verbose dry-run: `-O3 -DNDEBUG`, no
  `DEBUG_ENABLED`/`DEV_ENABLED` (`g++` MinGW-w64 GCC 16.2.0). Baseline `c8aa082` release DLL SHA-256
  `9ec5cc4a...84ed2a`; current `d99f0ce` release DLL SHA-256 `4d8073e9...4204f`. The needed
  64-object godot-cpp release dependency closure was compiled with the same exact release flags
  and linked into both labels; no debug-compiled godot-cpp object is linked. Runtime engine was
  the same official Godot 4.7.2-stable editor console binary (SHA-256
  `c8f0a6bc...643`, headless) used for the debug benchmark; the release export-template binary
  was not used because it refuses command-line project paths (path overrides disabled at engine
  compile time). Exact flags, support-archive method, hashes and assertion evidence are in
  `docs/evidence/2026-12-19-far-band-review/release-continuous-focus/build-config.md`. The retained source DLL hashes match the manifest. **The benchmark records the source DLL identity, but does not independently establish the hash of the DLL loaded from the staged project directory for every run.** Per-run staging hashes/logs were not retained; see `release-continuous-focus/review-cleanup-notes.md`.
- **Scenario unchanged:** 10k/50k single/multi; constant 300-340 m ring; focus moves on the 20 m
  circle every tick; 20 warm-up ticks; 200 measured ticks with profiling disabled; separate
  120-tick profiling window; 3 fresh-process trials/cell with actual alternating order recorded
  (trial 1: baseline then current; trial 2: current then baseline; trial 3: baseline then current).
  Host: Windows 10.0.19045, AMD A9-9420 / Radeon R5, 2 logical CPUs, 8 GB physical reported,
  headless. This is a continuous-focus worst-case workload: focus moves every tick, both baseline and current performed full rebuilds on every measured tick, and neither performed clean or incremental ticks; it does not measure clean-tick or sparse-movement performance. All 24 trial processes exited 0 with `status=ok`, `validation.ok=true`; no matrix trial was discarded or failed. Evidence: `docs/evidence/2026-12-19-far-band-review/release-continuous-focus/`
  (`raw/` 24 logs, `trials.json`, `run-manifest.json`, `summary.md`, `summary.json`,
  `methodology.md`, `build-config.md`, `assertion-evidence.txt`).
- **Release tick times (aggregated 600 samples per cell over 3 trials; nearest-rank p50/p95/p99, ms):**

| Count | Archetype | Baseline mean | Current mean | Mean delta | Baseline p95 | Current p95 | Baseline p99 | Current p99 |
|---:|---|---:|---:|---:|---:|---:|---:|---:|
| 10,000 | single | 1.367 | 1.434 | +0.067 ms (+4.91%) | 1.532 | 1.575 | 2.051 | 1.762 |
| 10,000 | multi | 2.717 | 2.806 | +0.089 ms (+3.28%) | 3.227 | 3.414 | 3.701 | 3.897 |
| 50,000 | single | 6.892 | 7.437 | +0.545 ms (+7.91%) | 7.523 | 8.192 | 8.729 | 9.695 |
| 50,000 | multi | 13.201 | 13.809 | +0.608 ms (+4.61%) | 14.080 | 15.343 | 15.513 | 16.559 |

- **Per-trial mean values (ms) and variance across the 3 trials:** 10k single baseline
  [1.349, 1.380, 1.372] var 0.00025, current [1.434, 1.448, 1.421] var 0.00017; 10k multi
  baseline [2.835, 2.684, 2.632] var 0.01119, current [2.808, 2.810, 2.800] var 0.00003;
  50k single baseline [6.920, 6.844, 6.911] var 0.00176, current [7.423, 7.405, 7.483] var
  0.00165; 50k multi baseline [13.293, 13.107, 13.204] var 0.00861, current [13.940, 13.655,
  13.834] var 0.02081. Per-trial p50/p95/p99/min/max and raw per-tick samples are in
  `trials.json`; p95/p99 trial ranges are in `summary.md`.
- **Counters:** all cells had **360/360 full rebuilds**, 0 clean, 0 incremental on both labels.
  Identical per-tick averages on both (baseline derived from c8aa082 per-tick
  `far_entities`/`far_layers` and capacity schedule; current measured detailed counters matched
  derivations exactly): 10k = 16,384 slots scanned, 10,000 dirty/far entities, 10,000 transforms
  single / 20,000 multi, 1/2 uploads, 786,432/1,572,864 upload bytes, 1/2 AABB updates;
  50k = 65,536 slots, 50,000 entities, 50,000/100,000 transforms, 1/2 uploads,
  3,145,728/6,291,456 bytes, 1/2 AABB updates. Current measured `visibility_writes=0` and
  `visibility_changes=0` per tick in the steady counter window; baseline c8aa082 predates these
  counters (n/a, not claimed measured).
- **Outcome A (smaller measured release regression; 10k multi not distinguishable):** the
  measured means are higher in all four cells (+4.91% / +3.28% / +7.91% / +4.61%; +0.067 to
  +0.608 ms). However, the 10k multi trial means overlap (baseline 2.835, 2.684, 2.632 ms vs
  current 2.808, 2.810, 2.800 ms), so its +3.28% (+0.089 ms) difference is not distinguishable
  from run-to-run variation with only three process-level trials. The other three cells show
  consistently higher current-build measurements in this experiment. These findings are limited to one host and should not be treated as a general hardware performance guarantee. Specifically, this is one constrained 2-logical-CPU laptop host; no statistical significance is claimed (any t-test description would be exploratory/descriptive only). The measured difference remains smaller than the +8.56% to
  +17.45% debug deltas in section 10.7. The debug-only invariant validator may contribute to the
  larger debug-build overhead. Its individual contribution was not isolated; compiler
  optimization and dependency-build differences also distinguish the debug and release
  configurations. No focus-invalidation architecture or implementation optimization was changed.

**Debug assertion verification (F2/F5):** release preprocessing with the release flags has
2 occurrences of `validate_far_membership_invariant` (declaration+definition) and 0 of
`DEV_ASSERT failed`; debug preprocessing has 4 and 33 respectively. The release current and
baseline DLLs contain 0 `DEV_ASSERT failed`/`FATAL: DEV_ASSERT` strings (debug DLL contains
12 each). The author reports that the release DLL passed 249/249 checks. The raw log for that specific run was not retained in the committed evidence, so this claim is not independently reproducible from the archived artifacts. The separate `final-verification/` logs are not a release-DLL-specific raw log. Thus the debug-only membership validator is not executed by either release binary; no production instrumentation or assertion semantics were changed.

### 11.2 F1 - Defensive incremental fallback remains untested by design

No existing public lifecycle/test fixture can corrupt the internal preflight state without
mutating production code or adding a public/testing API: structural layer failures are caught
before the moving scan; moving scan only appends verified dense/state/archetype members; no
script callback/signal runs between preflight and mutation; and public mutation paths invalidate
full state or refresh moving tracking. Adding a debug hook for this branch was judged too
intrusive for a low-priority defensive comment. The branch is documented as defensive-only in
`docs/architecture.md` and section 10.2, remains untested directly, and surrounding invariants
are covered by T26/T28, dirty/motion parity and the 249-test suite. The debug invariant assertions are limited one-directional checks and are not proof of incremental correctness (section 13).
No implementation change was made.

### 11.3 F3 - Non-finite position behavior documented (intentional defensive change)

Added concise behavior/limitations notes in `docs/api.md` and `docs/architecture.md` (and
maintained section 10.6): non-finite focus is unresolvable (transitions skipped, far visuals
hidden); non-finite frozen positions are excluded from far membership and never activated;
non-finite slot yaws are excluded from membership via the shared finite predicate but are not
checked by the activation scan; non-finite active positions deactivate on the next tick with a
resolvable focus; non-finite velocity stays in moving-list scan bookkeeping but produces no far
work. T28 covers NaN values; +/-Infinity is not separately tested. This does not claim all
non-finite state is repaired/sanitized. Implementation unchanged.

### 11.4 F4 - UTF-8 BOM removed

`demo/test/run_tests.gd` had a leading UTF-8 BOM (`EF BB BF`). Commit `963bf4f` removes only
those 3 bytes from the stored Git blob (164,777 -> 164,774 bytes; the stored blob remains LF-only
with 3,346 LF line endings, consistent with `.editorconfig`/`.gitattributes`; `git diff` shows only
the first-line BOM change). In the author's local working-tree checkout, the file has 3,346 CRLF
line endings because `core.autocrlf=true`; that local checkout representation (168,123 -> 168,120
bytes) is not the repository blob. No script line endings were changed during this cleanup.

### 11.5 F5 - `DEV_ASSERT` behavior documented

Added a **Debug-only invariant validation** note to `docs/architecture.md`: the membership
invariant is asserted under `#ifdef DEBUG_ENABLED` after full rebuilds; `DEV_ASSERT` traps on
failure rather than attempting runtime recovery; `validate_far_membership_invariant()` costs
O(capacity + far-band members + archetypes), is one-directional (does not scan capacity for
omitted in-band FROZEN members), and is not run after incremental updates; `template_release`
compiles the assertion out and does not execute the validator. Assertion semantics unchanged;
release binary verification above confirms omission. See section 13 for the follow-up wording.

### 11.6 F6 - Visibility counters and disabled-tick wording corrected

- Code inspection confirms `set_far_layer_visibility()` returns early when a layer is already in
  the desired state, so `visibility_writes` and `visibility_changes` both count actual effective
  visibility changes and are currently equal. Updated `docs/api.md` and `docs/architecture.md`
  counter descriptions (documentation-only; no profiling API/schema change).
- Repeated disabled/no-focus ticks with a cached hidden state still perform an O(layers)
  read-only `is_visible()` inspection to catch externally re-shown layers. They do **not**
  perform a full-capacity scan, transform/populate work, buffer uploads, AABB updates, or
  `set_visible()` writes when all layers are hidden. Corrected `docs/architecture.md`,
  `docs/api.md`, `docs/performance.md` and section 10.1 to distinguish read-only inspection from
  zero work. Clean focus-resolved ticks retain their zero work after O(archetypes+layers)
  validation; T26/T28 zero-write/scan assertions remain green.

### 11.7 F7 - NaN velocity tracked but intentionally unchanged

Inspected moving-list logic (`refresh_slot_moving`, `prune_moving_slots`,
`validate_moving_slot_invariant`) and integration: `v != 0.0f` is true for NaN, so a slot with
NaN velocity stays in the moving list and its integrated position becomes non-finite; the shared
finite far predicate excludes it (and `far_membership`/full rebuild excludes it), it produces no
dirty far transform/upload/AABB work, and each tick only incurs moving-list scan bookkeeping. If
it was previously far, the next tick membership-change full rebuild removes it. No correctness
or material performance issue was demonstrated, so implementation is unchanged; documented as
an observation in `docs/architecture.md` and this section. T28 exercises NaN velocity only; the
same non-zero `!=` comparison also classifies +/-Infinity as non-zero, but that is not separately
tested.

### 11.8 Final local verification and CI status

- **Remote CI:** earlier runs at `d99f0ce` (push `50519412089`, PR `50519417748`) both completed
  success with all 14 jobs green. Current remote head `d4bb819` push run `50525665253` and PR run
  `50525671297` also completed **success** with 14/14 jobs each (independently inspected via
  `gh run view`), including Windows cpp/hybrid builds, MSVC build and tests, CMake,
  Linux/macOS/Android/Web, determinism, and 4.6/4.8 smoke tests. The D1-D11 cleanup is
  documentation/evidence-only and has no new pushed commit or CI run of its own.
- **Post-change local verification** (logs in `final-verification/`):
  - Headless Godot 4.7.2 cpp: **249/249 PASS** (T26 8, T27 38, T28 39; 0 failures).
  - Headless Godot 4.7.2 hybrid: **249/249 PASS**.
  - Headless Godot 4.6 cpp: **249/249 PASS**.
  - Headless Godot 4.8 cpp: **249/249 PASS**.
  - Determinism cpp and hybrid: both `-5838515512877347396`.
  - Dirty/motion parity: PASS 3/3 each on Forward+/Mobile/Compatibility and Forward+ 4.6/4.8.
  - Proxy parity: PASS 7/7 each on the same five configurations.
  - Source parity: PASS 4/4 each on Forward+/Mobile/Compatibility.
  - `git diff --check`: clean at that verification point; no historical evidence or raw debug
    logs modified; no public methods/properties/signals, Rust FFI, save format or architecture changes.
  - **Provenance limitation:** the 19 `final-verification/` logs contain no embedded commit or extension-binary hash metadata (source-parity logs record `"commit":"unknown"`); exact binary/commit identity is not independently established from their contents. Original logs were not edited; see [`final-verification/PROVENANCE.md`](evidence/2026-12-19-far-band-review/final-verification/PROVENANCE.md).
- **Pushed commit sequence:** `7756f4f` (release benchmark/evidence), `963bf4f` (BOM removal),
  `d4bb819` (documentation clarification) are pushed on `phase2b-3-far-band-dirty`; remote head is
  `d4bb81904f6551d67697fa69f5509a99a3a21aa4`. PR #6 remains open; merge and release have not been
  authorized.

## 12. Final review cleanup D1-D11 (2026-12-20)

This is a documentation/evidence-only cleanup of the independent final review comments D1-D11.
No production C++, Rust FFI, public methods/properties/signals, save format, proxy, dirty-tracking,
focus-invalidation, or benchmark timing/sample code was changed; original raw logs and measured
JSON values were preserved unchanged (the three JSON evidence files remain valid). The Phase 2B-3
`get_stage_profile()` additive Dictionary keys remain as documented in section 1.

- **D1 repository status:** updated to remote branch head `d4bb81904f6551d67697fa69f5509a99a3a21aa4`
  with push run `50525665253` and PR run `50525671297` both verified completed success (14/14 jobs
  each), PR #6 open, merge/release not authorized. Historical `d99f0ce` CI run references remain
  labelled as earlier runs.
- **D2 comment count:** section 11 corrected to **seven comments (F1-F7)**.
- **D3 encoding:** execution-order wording replaced with ASCII trial descriptions (no corrupted
  arrow characters).
- **D4 staged DLL identity:** disclosed in `release-continuous-focus/review-cleanup-notes.md`,
  `methodology.md` and `build-config.md`: source DLL hashes are recorded. **The benchmark records the source DLL identity, but does not independently establish the hash of the DLL loaded from the staged project directory for every run.** Behavioral fingerprints are supporting evidence only.
- **D5 missing release-DLL raw log:** the author-reported release-DLL 249/249 check is now
  explicitly labelled as lacking a retained raw log and not independently reproducible from the
  committed evidence; the separate `final-verification/` configuration logs are not substituted
  for it. Wording corrected in `assertion-evidence.txt`, `build-config.md`, `methodology.md` and
  this report.
- **D6 debug-validator attribution:** causal wording qualified in `methodology.md`: The debug-only invariant validator may contribute to the larger debug-build overhead. Its individual contribution was not isolated; compiler optimization and dependency-build differences also distinguish the debug and release configurations. No experiment was changed to isolate it.
- **D7 10k multi statistics:** added qualified interpretation across `methodology.md`,
  `review-cleanup-notes.md`, `docs/performance.md` and this report: measured means are higher in
  all four release cells, but 10k multi trial means overlap (baseline 2.632-2.835 ms vs current
  2.800-2.810 ms), so its +3.28% difference is not distinguishable from run-to-run variation with
  three process-level trials. The other three cells are consistently higher in this experiment;
  findings are limited to one constrained 2-logical-CPU laptop host, and no statistical
  significance is claimed. Raw values and trial counts remain unchanged.
- **D8 final-verification provenance:** added `final-verification/PROVENANCE.md`; the 19 logs lack
  embedded binary/commit hashes and source-parity logs contain `"commit":"unknown"`. Original
  logs are preserved unedited; exact binary/commit identity is not independently established from
  their contents.
- **D9 historical debug overhead:** corrected section 10.7 to debug-build absolute overhead
  approximately **0.25-1.5 ms/tick** across 10k-50k (+0.260, +0.257, +1.171, +1.481 ms for 10k
  single/multi, 50k single/multi), labelled debug data and kept distinct from release results.
- **D10 CRLF vs stored LF:** clarified section 11.4: the stored Git blob is LF-only (164,777 to
  164,774 bytes; 3,346 LF endings) per `.editorconfig`/`.gitattributes`; the local working-tree
  checkout shows 3,346 CRLF endings because `core.autocrlf=true` (168,123 to 168,120 bytes). No
  script line endings were changed in this cleanup.
- **D11 percentage consistency:** deltas use two decimal places from unrounded means. Release:
  10k single **+4.91%**, 10k multi **+3.28%**, 50k single **+7.91%**, 50k multi **+4.61%**.
  Historical debug: 10k single **+17.45%**, 10k multi **+8.56%**, 50k single **+15.26%**, 50k
  multi **+10.18%**. Corrected the methodology's earlier 10k-single delta rounding and range
  wording in performance/report.

Detailed cleanup addenda: [`release-continuous-focus/review-cleanup-notes.md`](evidence/2026-12-19-far-band-review/release-continuous-focus/review-cleanup-notes.md),
[`final-verification/PROVENANCE.md`](evidence/2026-12-19-far-band-review/final-verification/PROVENANCE.md).

## 13. Non-blocking final review follow-up (2026-12-21)

This documentation-only follow-up addresses five non-blocking review comments without changing
source, tests, benchmark scripts/data, raw logs, public behavior or CI.

- **F1 `get_stage_profile()` additive surface:** the method keeps its zero-argument signature and
  the 13 pre-existing keys, and returns 24 additive keys (12 detailed timings + 12 counters; 37
  total). This is an additive, script-visible data/API surface change; callers enumerating all
  keys see the additions. The phase is therefore not described as having no public API surface
  change. Documented in `docs/api.md`, `docs/architecture.md`, `docs/performance.md` and
  sections 1-2.
- **F4 debug invariant validator scope:** `validate_far_membership_invariant()` runs only under
  `DEBUG_ENABLED` after full rebuilds (asserted by `DEV_ASSERT`), costs
  O(capacity + far-band members + archetypes), and checks listed `far_indices` members for bounds,
  FROZEN state, owning archetype, exact unique dense back-reference, shared finite in-band
  membership, and equality with the positive dense-entry count. It is one-directional: it does
  not scan all FROZEN slots for omitted in-band members and is not called after incremental dirty
  updates. It does not inspect uploaded buffers, counters, layer transforms/meshes/materials,
  custom AABBs or visibility; passing it is not proof of incremental correctness. Runtime
  T26/T28, dirty/motion parity and source reasoning supply the incremental evidence, complemented
  by the separate moving-slot invariant after compaction/prune/reset. Documented in
  `docs/architecture.md`, `docs/api.md` and section 2.
- **F5 external far-layer reparenting/detachment and mutation:** supported recovery is limited to
  external far-layer node freeing/queue-freeing (replacement on a later non-empty full rebuild)
  and direct local `visible` toggles. Clean validation checks stored `ObjectID`, queued state,
  local `is_visible()`, bounds/capacity and retained MultiMesh, not `get_parent()`,
  `is_inside_tree()` or `is_visible_in_tree()`. Reparenting or detaching a live layer node is
  unsupported and is not automatically detected or repaired; a full rebuild updates the same
  node rather than reattaching or replacing it. External MultiMesh buffer, `visible_instance_count`
  and custom-AABB mutations are not detected on clean ticks; full rebuild overwrites them and an
  incremental upload affecting the layer writes the retained full CPU buffer (plus guarded custom
  AABB when retained bounds changed). Mesh/material/MultiMesh resource replacement or authored
  config changes require a new archetype/world or fresh manager. No resync API is added.
  Documented in `docs/architecture.md`, `docs/api.md` and section 2.
- **F6 non-finite behavior:** non-finite resolved focus is unresolvable (transitions skipped, far
  visuals hidden; a later finite focus rebuilds); non-finite FROZEN positions are excluded from
  membership and never activated; non-finite yaw excludes a slot from membership but is not
  checked by the activation scan; a non-finite ACTIVE position deactivates on its next tick with
  resolvable focus; non-finite velocity (`v != 0.0f`) stays in moving-list scan bookkeeping,
  integrates to a non-finite position, and produces no far work. T28 exercises NaN
  position/yaw/velocity/focus and finite-focus recovery; +/-Infinity follows the same
  `std::isfinite` paths but is not separately tested. Documented in `docs/architecture.md`,
  `docs/api.md` and section 2.
- **F7 performance claim qualifiers:** headline clean-frozen figures (50k single 10.247 -> 0.652
  ms; multi 18.846 -> 0.770 ms) are labelled `template_debug` headless measurements. Rendered
  figures identify the single host (Windows 10 / AMD A9-9420 / Radeon R5 M330), official Godot
  4.7.2-stable runtime, Forward+ Vulkan 1.2.170, 1280x720, proxy geometry, trial imbalance (2
  current vs 3 historical baseline), GPU/host-load effects and the non-pure-CPU caveat. Release
  continuous-focus results remain unchanged (+4.91% 10k single, +3.28% 10k multi, +7.91% 50k
  single, +4.61% 50k multi) with explicit every-tick focus movement, 360/360 full rebuilds, 0
  clean/incremental ticks, three process-level trials on one constrained host, the 10k multi
  overlap/indistinguishable caveat, and no universal hardware claim. Raw benchmark data and
  measured JSON values were not changed.
