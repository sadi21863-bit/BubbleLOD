# Performance notes

BubbleLOD is measured with a headless benchmark that drives the same ticks the manager runs in a game. This page explains what the numbers mean and how to reproduce them; the recorded envelope lives in [`architecture.md`](architecture.md#performance-envelope).

## What the benchmark measures

- **Spawn cost** — wall time to create the requested entity count in the SoA store.
- **Tick p50 / p95 / p99 / max / mean** — CPU time per simulation tick, across 240 forced ticks, with the focus orbiting at 300 m.
- **Band counts** — how many entities were active, frozen, and uploaded to the far-visual band.
- **Stage profile (optional)** — per-tick timings for integration, activation scan/sort, node acquisition/activation, deactivation, far collection, far transform/bounds generation, and MultiMesh upload, enabled with `--profile` (`set_profiling_enabled(true)`).
- **Multi-mesh and registration** — `--archetype=multi` runs the two-visible-mesh test archetype; `benchmark_registration.gd` measures `pool=0` and `pool=512` registration with far visuals on/off.

The far band is optional. Run with `--no-far` to measure the tier swap without the MultiMesh upload. The headless benchmark is CPU-only; it does not measure rendered FPS, GPU time, or draw calls. Use the windowed rendered benchmark below for rendered frame/GPU/draw-call measurements.

## Running it

```shell
godot --path demo --headless --script res://test/benchmark.gd
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --no-far
godot --path demo --headless --script res://test/benchmark.gd -- --kinematics-only
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --archetype=multi
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --profile
godot --path demo --headless --script res://test/benchmark_registration.gd
```

`--count` sets the entity count (default 100,000), `--no-far` disables the far-visual band, `--kinematics-only` measures frozen integration alone, `--archetype=multi` swaps in the multi-mesh test scene, and `--profile` enables stage timings. The script needs a built library; see the [Building section](https://github.com/sadi21863-bit/BubbleLOD#building) in the repository README.

The 2026-12-18 multi-count CPU baseline, before/after profiler comparison, stage breakdown and registration measurements are in the repository report `docs/benchmark-baseline-2026-12-18.md`. It records environment, method, raw medians, and the shared-laptop noise caveat.

## Rendered benchmark (windowed)

The rendered benchmark runs with a real rendering context (do not pass `--headless`) and leaves the existing headless CPU benchmark unchanged. It compares active-only, invisible frozen, far-visual-only and mixed populations on a fixed camera/field for single- and multi-mesh archetypes, plus the Phase 2B-3 static/sparse/all-moving/transition scenarios. It reports frame-time distribution (mean/p50/p95/p99/max), average FPS, 1% low FPS, CPU frame time (simulation + viewport CPU render time), GPU viewport time where the backend exposes it (Vulkan; Compatibility reports unavailable as JSON `null`, not zero), draw calls, validated active/rendered instances, visible MultiMesh layers/instances, tier counts and memory.

Run built-in pixel/transform/transition verification (needs a window):

```shell
godot --path demo --rendering-method forward_plus --resolution 1280x720 --audio-driver Dummy --script res://test/rendered_benchmark.gd -- --verify-only
```

Run one measured scenario with either source far meshes or authored proxy far meshes (omit `--far-geometry` to default to `source`):

```shell
godot --path demo --rendering-method forward_plus --resolution 1280x720 --audio-driver Dummy --script res://test/rendered_benchmark.gd -- --scenario=mixed --archetype=single --far-geometry=proxy --count=50000 --warmup=1.5 --duration=3.0 --min-samples=5 --max-duration=15.0 --commit=<sha> --trial=1
```

Run an independent-trial matrix (fresh process per trial, raw logs + JSONL) and summarize it:

```shell
python tools/run_rendered_benchmark.py --godot "<godot-console-executable>" --backend forward_plus --counts 10000,25000,50000,100000 --archetypes single,multi --scenarios active_only,frozen_no_far,frozen_far,mixed --trials 3 --warmup 1.5 --duration 3.0 --min-samples 5 --max-duration 15.0 --out-dir rendered-benchmark-output/forward_plus
python tools/summarize_rendered_benchmark.py rendered-benchmark-output/forward_plus --json-out rendered-benchmark-output/summary.json --md-out rendered-benchmark-output/summary.md
```

The 2026-12-18 Forward+ multi-count matrix, Mobile/Compatibility 10k cross-checks, failure notes, bottleneck analysis and raw evidence links are in the repository report `docs/rendered-benchmark-2026-12-18.md`. Notes: rendered frame times in the 2026-12-18 and 2026-12-19 reports are desktop numbers from debug-configured (`template_debug`) extension builds on an AMD A9-9420 / Radeon R5 M330 Windows 10 host using the official Godot 4.7.2-stable runtime (Forward+ Vulkan, Mobile Vulkan, or Compatibility ANGLE as stated); they include GPU and host-load effects and are not pure CPU measurements or comparable to headless CPU tick times. Raw draw-call counters differ by backend (Forward+ batches identical meshes; a MultiMesh layer count is not equal to a draw-call count), and the engine's raw object counter can include hidden child meshes, so the benchmark reports validated visible instances separately. Verification and every measurement also check active-vs-far parity, nested transforms/materials, bounds, transitions, hidden meshes/parked nodes and exact visible primitive counts.

## Far-band clean fast path and incremental dirty tracking (Phase 2B-3, 2026-12-19)

`update_far_visuals()` now keeps runtime-only far membership/dense indices and moving-slot tracking. Unchanged ticks with valid far layers skip far scanning, transform/bounds/population, full-buffer uploads, custom-AABB updates and visibility calls (the rest of the simulation tick still runs). When only frozen far members with non-zero velocity move and membership is stable, only those dirty members are rewritten and each affected layer still performs one full packed-capacity `MultiMesh.set_buffer()` call — there is no partial GPU range upload in the MultiMesh API. Structural/membership/focus/radius/load/external-layer changes use the existing full-rebuild fallback; conservative bounds expand on dirty updates and are recomputed exactly after 600 dirty-update ticks or 2x diagonal growth. Existing method signatures, properties, signals, proxy/material rules, lifecycle behavior and save format v2 are unchanged; the sole script-visible API-surface change is the additive `get_stage_profile()` Dictionary keys documented below (no new method, property or signal).

Opt-in `get_stage_profile()` remains a zero-argument method returning its original 13 keys plus 24 additive keys (12 detailed timings and 12 counters; 37 total); its counters now distinguish clean ticks (`dirty_entities=0`, `far_layers=0`, zero transforms/uploads/AABB/bytes/visibility writes), incremental updates (`dirty_entities` and `transforms_written` equal dirty far members per layer; `far_layers`, `multi_mesh_uploads`, `buffer_upload_bytes`, `aabb_updates` describe affected layers) and full rebuilds (`slots_scanned>0`, dirty equals far members). `far_entities` remains the current band count and `far_layers_total` the configured layer count. The detailed stage timings and counters keep their previous profiling-only overhead behavior; disabled profiling executes no per-entity clock calls.

**Measured clean-tick result (2026-12-19, `template_debug` headless, one documented Windows laptop host; median across three trials per cell):** at 50,000 frozen far entities, unchanged-band tick medians fell from 10.247 ms to 0.652 ms for single-mesh (-93.6%) and from 18.846 ms to 0.770 ms for multi-mesh (-95.9%), with steady profiling counters showing zero far scans, transforms, uploads, AABB updates, upload bytes and visibility writes. These are debug-build measurements on a single old Windows laptop host, not a general performance guarantee; detailed methodology, raw logs and supporting reports are in the repository at `docs/far-band-dirty-tracking-2026-12-19.md` and `docs/evidence/2026-12-19-far-band-dirty/`.

Additional benchmark scenarios (shared `--` arguments for `profile_far_band.gd` and `rendered_benchmark.gd` via `far_benchmark_scenarios.gd`): `frozen_far_sparse`/`mixed_sparse` (1% of far members moving with membership-stable horizon-safe velocities), `frozen_far_moving`/`mixed_moving` (all far members moving), and `transitions` (scripted focus toggles every 15 ticks exercising full-rebuild fallback while counts stay constant). The headless profiler selects `--scenarios=<comma list>` (default `frozen_far`) with `--counts=... --archetypes=... --ticks=...`; `tools/summarize_far_profile.py` aggregates raw logs. The rendered benchmark accepts the same scenario names in `--scenarios`; `tools/run_rendered_benchmark.py` and `tools/summarize_rendered_benchmark.py` work unchanged with those names and record motion metadata. Full implementation report, verification, raw logs and 10k/25k/50k + 100k Forward+ proxy results are in the repository at `docs/far-band-dirty-tracking-2026-12-19.md` and `docs/evidence/2026-12-19-far-band-dirty/`. The report's headless profiling and rendered figures are `template_debug` measurements on the documented single host; release-build continuous-focus results are reported separately below and are not combined with the debug figures.

**Continuous-focus follow-up benchmark (2026-12-19):** `demo/test/benchmark_continuous_focus.gd` holds a constant far ring and moves focus every tick (circle radius 20 m), so focus invalidation takes the full-rebuild path every tick; `tools/summarize_continuous_focus.py` aggregates repeated fresh-process trials. The first measurements used `template_debug` extension builds (with `DEBUG_ENABLED`): comparing baseline `c8aa082` vs review-fixed `6a3df4f` (10k/50k single/multi, 3 trials/cell on the documented single Windows 10 / AMD A9-9420 host, headless Godot 4.7.2, profiling-disabled timing + separate profiling counter window) showed 360/360 full rebuilds and identical per-tick counters (50k single: 65,536 slots, 50,000 transform writes, 1 upload/3,145,728 bytes, 1 AABB update; 50k multi: 2 uploads/6,291,456 bytes, 100,000 transform writes, 2 AABB updates); debug current mean was 8.56-17.45% higher (50k single 7.675 -> 8.846 ms; 50k multi 14.549 -> 16.030 ms). Raw debug evidence remains in the repository at `docs/evidence/2026-12-19-far-band-review/continuous-focus/`.

**Release-build validation of the same workload (2026-12-19):** re-running baseline `c8aa082` vs current `d99f0ce` with release-configured extension builds (`template_release`, `-O3 -DNDEBUG`, no `DEBUG_ENABLED`; debug-only membership validator absent, verified) and the same official Godot 4.7.2 editor console runtime/machine/matrix (24 fresh processes, 0 invalid) gave mean 1.434 vs 1.367 ms (10k single), 2.806 vs 2.717 ms (10k multi), 7.437 vs 6.892 ms (50k single) and 13.809 vs 13.201 ms (50k multi): **+4.91%, +3.28%, +7.91% and +4.61% mean differences (+0.067 to +0.608 ms)**. The measured means are higher in all four cells. However, the 10k multi trial means overlap (baseline 2.632-2.835 ms vs current 2.800-2.810 ms; three process-level trials per label), so its +3.28% difference is not distinguishable from run-to-run variation with only three process-level trials. The other three cells show consistently higher current-build measurements in this experiment. These findings are limited to one host and should not be treated as a general hardware performance guarantee. Specifically, this is one constrained 2-logical-CPU laptop host, and no statistical significance is claimed (any t-test description would be exploratory/descriptive only). The debug-only invariant validator may contribute to the larger debug-build overhead. Its individual contribution was not isolated; compiler optimization and dependency-build differences also distinguish the debug and release configurations. On this worst-case workload (focus moves every tick), both baseline and current performed 360/360 full rebuilds and 0 clean/0 incremental ticks, with identical per-tick counters; current measured visibility writes/changes were 0 over the steady counter window (layers already visible; baseline visibility counters did not exist). Full release logs, manifest, build flags, assertion evidence and methodology are in the repository at `docs/evidence/2026-12-19-far-band-review/release-continuous-focus/`. The retained source DLL hashes identify source artifacts only; per-run staged DLL identity is not independently established (`review-cleanup-notes.md`), and the author-reported release-DLL 249-check run lacks a retained raw log and is not independently reproducible from archived evidence. Clean-tick/dirty savings remain as measured above; no focus-invalidation architecture change was made. These laptop numbers are not a broad hardware claim.

## Authored far-visual proxies (Phase 2B, 2026-12-19)

`register_archetype()` accepts an optional fourth `far_proxies: Dictionary = {}` mapping strict relative `NodePath` keys to authored `Mesh` resources for visible far layers. Active nodes always use the original scene; unmapped layers fall back to source; source-resolved surface materials (including `null`) and `material_overlay` remain authoritative; invalid mappings or proxy bounds abort registration atomically; normalized proxy configuration participates in idempotent re-registration. See [API reference](api.md) and [architecture](architecture.md#far-visual-band).

The rendered benchmark adds `--far-geometry=source|proxy`. The 2026-12-19 Forward+ source-vs-proxy matrix (10k/25k/50k, single/multi, all four scenarios, 3 trials; Mobile/Compatibility 10k 2-trial cross-checks) is recorded in the repository at `docs/far-visual-proxies-2026-12-19.md` with raw evidence under `docs/evidence/2026-12-19-far-visual-proxies/`. These are rendered frame-time measurements from debug-configured (`template_debug`) extension builds on the documented single Windows 10 / AMD A9-9420 / Radeon R5 M330 host using official Godot 4.7.2-stable and Forward+ Vulkan 1.2.170 (Mobile/Compatibility as stated); frame times include GPU and host-load effects and are not pure CPU improvements or headless tick timings. Key results: authored proxies reduce triangles from 4,224 to 80 (single, 52.8x) and 4,228 to 82 (multi, 51.6x); Forward+ frozen-far frame mean falls 94.8-96.9% for single and 95.5-96.3% for multi at 10k-25k (81.2% at 50k multi, where two far layers shift the bottleneck to CPU update/upload); mixed frame mean falls 83.2-87.7%; active-only and frozen-no-far counts/geometry stay unchanged. The benchmark derives expected primitive counts from surface primitive types and element counts and proves each proxy layer uses its configured proxy mesh rather than the source. 100k was not rerun because Phase 2A hit Forward+ Vulkan TDR on source 100k frozen-far; Phase 2B-3 upload/spatial work is the recommended next step.

## Reading the numbers

- The recorded envelope uses a 512-node pool and 240 forced ticks on a Windows desktop with Godot 4.7.2 in single precision.
- The CPU model of the development laptop was not recorded, so treat the numbers as relative, not absolute.
- The p95 values are much larger than the medians because the first far-visual tick includes MultiMesh allocation and the buffer is re-uploaded as entities move between tiers.
- The demo scene (10,000 entities) is the low end of the range; 100,000 is the stress case.
- These are desktop numbers on an old laptop CPU, not mobile ones. 100,000 entities is beyond the recommended count for a 60 Hz tick on the target Android hardware.

## Practical guidance

- Raise `activate_radius` only as far as gameplay needs; every active entity is a scene node.
- Set `pool_max_size` when memory matters, and connect `pool_exhausted` to see when the cap is reached.
- Disable the far band (`far_visual_radius = 0`) if distant entities are not visible in your camera setup.
- Measure on your target hardware. The benchmark is CPU-side; GPU cost depends on the MultiMesh instance count and your materials.

## Community results

Benchmark reports from other CPUs, operating systems, Godot versions and devices are collected in GitHub issue [#5](https://github.com/sadi21863-bit/BubbleLOD/issues/5). The 2026-12-18 baseline was collected on an AMD A9-9420 (2 cores/2 threads, 7.47 GB RAM, Windows 10 19045) with Godot 4.7.2 headless and MinGW-w64 GCC 16.2.0; do not compare headless CPU numbers with rendered FPS or mobile results.
