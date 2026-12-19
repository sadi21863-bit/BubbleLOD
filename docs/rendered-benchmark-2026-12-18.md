# Rendered benchmark and GPU/frame-time analysis - 2026-12-18 (Phase 2A)

This is the Phase 2A windowed rendered benchmark for BubbleLOD. It measures actual rendered frame time, CPU/GPU split, draw calls, validated rendered instances, MultiMesh layers, memory and scaling across active-only, invisible frozen, far-visual-only and mixed populations, for single-mesh and multi-mesh archetypes. It is a measurement-only pass: no extension source, far-visual behavior, renderer or benchmark scene was optimized or redesigned.

The existing headless CPU benchmark (`demo/test/benchmark.gd`, `benchmark_registration.gd`) is unchanged. The new rendered benchmark lives in `demo/test/rendered_benchmark.gd` with reproducible runners in `tools/run_rendered_benchmark.py` and `tools/summarize_rendered_benchmark.py`.

## Environment and controlled setup

- **Benchmark/measurement commit:** `3d2cb5bac781c9557216572e8ec275a92dc2696d` (clean tracked tree; benchmark script and tools). Runner resumability (`6bb8d20`) and summary grouping (`83dcb0d`) changed only tooling; the Forward+ matrix was split across a host restart using the same benchmark commit.
- **Godot:** 4.7.2-stable (official, hash `ed1daf0bf001b61586d9930840f2f1394092c079`), Windows x86_64 console binary. Build: SCons/MinGW single-precision `template_debug` cpp profile.
- **Machine:** Windows 10 Home 10.0.19045; AMD A9-9420 RADEON R5 (2 physical/2 logical cores); 7.47 GiB physical RAM; AMD Radeon R5 M330 (shared with R5 graphics; reported total physical memory 8,017,076,224 B).
- **Rendering backends:**
  - **Forward+ (primary):** Vulkan 1.2.170, driver `vulkan`, method `forward_plus`, adapter `AMD Radeon (TM) R5 M330`. Viewport GPU timing available.
  - **Mobile (10k cross-check + 100k far fallback):** Vulkan 1.2.170, method `mobile`, same adapter. Viewport GPU timing available.
  - **Compatibility (10k cross-check):** OpenGL ES 3.0 via ANGLE 2.1.1 on D3D11 (`27.20.20903.8001`), driver `opengl3_angle`, method `gl_compatibility`. Godot reported GPU viewport timing as `0.0`; recorded as unavailable (`null` in JSON, `unavailable` in tables), never as zero-cost.
- **Window/settings:** 1280x720 windowed; VSync disabled (`vsync_mode=0`), `max_fps=0`; MSAA 2D/3D off, screen-space AA off, TAA off, debanding off, 3D scale 1.0. One DirectionalLight3D with `shadow_enabled=false` (no other shadow-casting lights); linear tonemap, ambient energy 0.65, solid dark background, glow/fog/SSAO/SSIL/SDFGI off. Audio driver Dummy. Settings were asserted by the script and recorded in every JSON result.
- **Controlled scene geometry:** A 1000x1000 m field (`[-500, 500]` in X/Z, Y=0), deterministic positions/yaw with seed `0xB0BB1E`, fixed camera at `(0, 950, 950)` looking at `(0, 0, 0)`, FOV 45, near 0.5, far 5000. Focus is fixed at the origin during warm-up and measurement (no focus orbit; zero default entity velocity) so the measured scene and tier membership are stationary.
  - **single:** `Wanderer.tscn`: one visible sphere, 1 surface, 4,224 triangles, one far layer.
  - **multi:** `far_visual_cases.gd` `make_multi_mesh_scene()`: visible sphere (1 surface, 4,224 triangles) + nested group with a visible two-surface quad mesh (2 surfaces, 4 triangles total) + one hidden mesh that must be skipped. Two visible mesh instances / two far layers (3 surfaces across the layers), 4,228 visible triangles per entity.
- **Scenarios** (same field, geometry, camera, lighting and duration; only manager radii/focus configuration changes):

| Scenario | activate / deactivate / far radii (m) | Expected population |
|---|---|---|
| `active_only` | 2000 / 2100 / 0 | Every entity active; far layer objects never created |
| `frozen_no_far` | 0 / 0 / 0 | Every entity frozen and invisible; 0 rendered instances |
| `frozen_far` | 0 / 0 / 2000 | Every entity frozen and inside the far band (all rendered via MultiMesh) |
| `mixed` | 150 / 180 / 450 | Active at d <= 150, far visuals at 150 < d <= 450, remaining entities frozen outside the far band |

`mixed` deterministic tier counts: 10k = 692 active / 5,716 far / 3,592 frozen outside; 25k = 1,790 / 14,238 / 8,972; 50k = 3,523 / 28,308 / 18,169; 100k = 6,943 / 56,645 / 36,412. In results, `frozen` is the manager's total frozen count (includes far-visual entities); `frozen_outside_far` is reported separately.

- **Simulation driver:** Manager `_physics_process` is disabled; the benchmark drives fixed 30 Hz simulation steps through `debug_force_tick()` from a per-frame accumulator (cap 4 ticks/frame, matching the manager's normal catch-up cap) inside `process_frame`. This makes simulation CPU time measurable without conflating it with GPU wait. `spawn_budget_per_frame=count`, `pool_allow_grow=true`, `pool_max_size=0`, `pool_size=0` (nodes created on demand during the first setup tick, excluded from measurement).
- **Warm-up/measurement:** Warm-up target 1.5 s (excluded; absorbs first-use pipelines and reachability). Measurement target 3.0 s of presented frames, extended until at least 5 frame samples (max 15 s). Fast scenarios produce hundreds of samples; slow 50k/100k cells produce 5-25 samples, so in those cells p95/p99/max are close to or equal to the worst sampled frame. Trials are independent fresh processes, run sequentially; medians across trials are shown. Full per-trial values/ranges are in `summary.json`, raw stdout/stderr in `raw-output.txt`.

### Metric definitions

- **Frame mean/p50/p95/p99/max (ms):** wall time between consecutive `RenderingServer.frame_post_draw` callbacks. Average FPS = 1000 / mean frame interval. **1% low FPS** = 1000 / mean of the slowest `max(1, floor(0.01 * samples))` frame intervals. Percentiles use nearest-rank indexing on sorted intervals.
- **CPU mean (ms):** per-frame `(scene process_frame -> frame_pre_draw)` plus `RenderingServer.viewport_get_measured_render_time_cpu(root)`. The first term includes the benchmark-driven simulation ticks and scene processing; the second is rendering-server CPU submission. It excludes GPU/present wait and outer engine loop/OS overhead. **Sim mean** is the timed subset spent in `debug_force_tick()` calls; **CPU render mean** is the viewport CPU render time.
- **GPU mean/p95 (ms):** `RenderingServer.viewport_get_measured_render_time_gpu(root)` on Vulkan backends. Compatibility's unavailable timer is JSON `null`.
- **Validated render counts:** `active_meshes` = active entities x visible active mesh instances per entity (2 for multi, hidden child excluded); `visible MM layers` = visible MultiMeshInstance3D layer objects; `visible MM instances` = sum of `visible_instance_count` across visible layers (multi draws every far entity once per layer, so 5,716 far entities x 2 layers = 11,432); `rendered_instances` = active visible mesh instances + visible MultiMesh per-layer instances. `frozen_outside_far` = frozen entities not rendered.
- **Draw calls / primitives:** raw `Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME` and `RENDER_TOTAL_PRIMITIVES_IN_FRAME`, cross-checked against `RenderingServer.get_rendering_info()`. Primitive counts are asserted equal to the exact expected visible triangle geometry on every measured frame, catching hidden/invalid geometry. The raw `RENDER_TOTAL_OBJECTS_IN_FRAME` monitor is kept in JSON but is not used as the visible-instance count: in the multi active case it counted the hidden nested MeshInstance3D (30,000 objects for 10,000 entities while only 20,000 mesh instances were visible and primitives stayed at 42,280,000 = visible geometry only).
- **Memory:** `static delta`/`video delta` are engine-reported `MEMORY_STATIC` and `RENDER_VIDEO_MEM_USED` differences versus before world creation, in MiB (bytes / 1,048,576). `MEMORY_STATIC` is Godot's allocator (extension C++ `std::vector` allocations are not included); OS process RSS was not measured.

### Exact commands

Verification preflight was run once per backend by the runner; measurement processes use `--verify=0` (each measurement still asserts counts, far-layer invariants, hidden meshes/parked nodes and exact primitives every frame). Runner commands used:

```powershell
$godot = "C:\Users\aditya\AppData\Local\Temp\opencode\toolchains\godot\Godot_v4.7.2-stable_win64_console.exe"
$bench = "3d2cb5bac781c9557216572e8ec275a92dc2696d"

# Built-in parity/transition verification for one backend (the runner runs this preflight):
& $godot --path demo --rendering-method forward_plus --resolution 1280x720 --audio-driver Dummy `
  --script res://test/rendered_benchmark.gd -- --verify-only --commit=$bench

# Full Forward+ matrix (96 runs = 4 counts x 2 archetypes x 4 scenarios x 3 trials):
python tools\run_rendered_benchmark.py --godot $godot --backend forward_plus `
  --counts 10000,25000,50000,100000 --archetypes single,multi `
  --scenarios active_only,frozen_no_far,frozen_far,mixed --trials 3 `
  --warmup 1.5 --duration 3.0 --min-samples 5 --max-duration 15.0 --timeout 240 `
  --out-dir docs\evidence\2026-12-18-rendered-benchmark\forward_plus --benchmark-commit $bench

# 10k cross-checks (16 runs each = 2 archetypes x 4 scenarios x 2 trials):
python tools\run_rendered_benchmark.py --godot $godot --backend mobile --counts 10000 `
  --archetypes single,multi --scenarios active_only,frozen_no_far,frozen_far,mixed --trials 2 `
  --warmup 1.5 --duration 3.0 --min-samples 5 --max-duration 15.0 --timeout 300 `
  --out-dir docs\evidence\2026-12-18-rendered-benchmark\mobile_10k --benchmark-commit $bench
python tools\run_rendered_benchmark.py --godot $godot --backend gl_compatibility --counts 10000 `
  --archetypes single,multi --scenarios active_only,frozen_no_far,frozen_far,mixed --trials 2 `
  --warmup 1.5 --duration 3.0 --min-samples 5 --max-duration 15.0 --timeout 300 `
  --out-dir docs\evidence\2026-12-18-rendered-benchmark\gl_compatibility_10k --benchmark-commit $bench

# Fallback for the two Forward+ 100k far-only cells that hit Vulkan TDR (6 runs):
python tools\run_rendered_benchmark.py --godot $godot --backend mobile --counts 100000 `
  --archetypes single,multi --scenarios frozen_far --trials 3 `
  --warmup 1.5 --duration 3.0 --min-samples 5 --max-duration 15.0 --timeout 300 `
  --out-dir docs\evidence\2026-12-18-rendered-benchmark\mobile_100k_frozen_far --benchmark-commit $bench --skip-verify
```

A single scenario can also be run directly, for example:
`godot --path demo --rendering-method forward_plus --resolution 1280x720 --audio-driver Dummy --script res://test/rendered_benchmark.gd -- --verify=0 --scenario=mixed --archetype=single --count=50000 --warmup=1.5 --duration=3.0 --min-samples=5 --max-duration=15.0 --commit=<sha> --trial=1`.
The exact full command line of every run is stored in `raw-output.txt` and `runs.jsonl`.

## Correctness verification and tests

Built-in `--verify-only` passed on **Forward+, Mobile and Compatibility** across four cases (`single`, `multi`, `nested_transform`, `large_offset_bounds`): active vs far pixel comparison had **0 / 921,600 differing pixels** and `max_delta=0` on every case/backend; coverage was real geometry coverage, not background (`single` 53,598 pixels; `multi` 20,356; `nested_transform` 48,508; `large_offset_bounds` 110,907). Layer counts/surfaces matched (`single` 1/1 [1 surface]; `multi` 2/2 [1, 2]; nested 1/1 [2]; large-offset 1/1 [1]); transforms matched with 0 error; custom AABBs enclosed transformed mesh corners; active <-> frozen/far transitions passed both ways; hidden mesh handling passed (2 visible layers from 3 active scenes, hidden child skipped).

Every completed measurement run passed per-frame structure invariants: expected active/far/frozen counts, dense/visible mesh counts, spot-checked active subtrees (visible vs hidden mesh total), no visible parked meshes, visible MultiMesh layer counts, visible instance counts equal `far_visual` per layer, and exact expected primitive count. 89/89 valid Forward+ runs plus all 16+16+6 cross-check runs passed invariants; failures below were renderer device loss or a runner timeout, not count/primitive discrepancies. The unchanged headless suite also passes: `TESTS PASS (0 failures)` (T1-T26, 167 checks in the current suite; Godot 4.7.2 headless).

## Forward+ primary results

All timing values are milliseconds per frame; medians across independent trials. `Static d`/`Video d` are MiB. Samples column is the median sample count per trial. Full per-trial ranges and p50/p95/p99/max for CPU/GPU are in [`evidence/2026-12-18-rendered-benchmark/summary.json`](evidence/2026-12-18-rendered-benchmark/summary.json) and the complete Markdown tables in [`summary.md`](evidence/2026-12-18-rendered-benchmark/summary.md).

### Forward+ 10k timing

| Scenario | Arch | OK/N | Samples | Avg FPS | 1% low FPS | Frame mean | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | Sim mean | CPU render | GPU mean |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| active_only | single | 3/3 | 20.0 | 6.61 | 6.58 | 151.3 | 151.2 | 151.9 | 151.9 | 151.9 | 63.4 | 54.4 | 8.9 | 148.9 |
| active_only | multi | 3/3 | 17.0 | 5.60 | 5.54 | 178.7 | 178.6 | 180.3 | 180.3 | 180.3 | 78.7 | 45.9 | 32.7 | 176.1 |
| frozen_no_far | single | 3/3 | 796.0 | 265.01 | 159.55 | 3.8 | 3.6 | 5.5 | 5.9 | 7.8 | 0.8 | 0.0 | 0.6 | 1.4 |
| frozen_no_far | multi | 3/3 | 796.0 | 265.25 | 164.08 | 3.8 | 3.7 | 4.7 | 5.7 | 6.5 | 0.7 | 0.0 | 0.6 | 1.4 |
| frozen_far | single | 3/3 | 17.0 | 5.37 | 5.33 | 186.4 | 186.3 | 187.7 | 187.7 | 187.7 | 18.0 | 17.1 | 0.7 | 182.9 |
| frozen_far | multi | 3/3 | 16.0 | 5.26 | 5.22 | 190.2 | 190.6 | 191.6 | 191.6 | 191.6 | 36.5 | 35.4 | 0.6 | 185.7 |
| mixed | single | 3/3 | 25.0 | 8.31 | 8.26 | 120.3 | 120.3 | 121.0 | 121.1 | 121.1 | 13.9 | 12.9 | 0.8 | 117.2 |
| mixed | multi | 3/3 | 25.0 | 8.16 | 8.10 | 122.5 | 122.5 | 123.2 | 123.5 | 123.5 | 23.9 | 21.3 | 2.4 | 119.1 |

### Forward+ 10k counts, draw calls, memory

| Scenario | Arch | Active | Far visual | Frozen outside | Active meshes | MM layers | Visible MM inst | Rendered inst | Draws | Primitives | Static d MiB | Video d MiB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| active_only | single | 10000 | 0 | 0 | 10000 | 0 | 0 | 10000 | 3 | 42240000 | 65.0 | 29.6 |
| active_only | multi | 10000 | 0 | 0 | 20000 | 0 | 0 | 20000 | 9 | 42280000 | 197.0 | 35.2 |
| frozen_no_far | single | 0 | 0 | 10000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| frozen_no_far | multi | 0 | 0 | 10000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| frozen_far | single | 0 | 10000 | 0 | 0 | 1 | 10000 | 10000 | 1 | 42240000 | 8.2 | 32.3 |
| frozen_far | multi | 0 | 10000 | 0 | 0 | 2 | 20000 | 20000 | 3 | 42280000 | 10.8 | 39.0 |
| mixed | single | 692 | 5716 | 3592 | 692 | 1 | 5716 | 6408 | 4 | 27067392 | 10.6 | 28.9 |
| mixed | multi | 692 | 5716 | 3592 | 1384 | 2 | 11432 | 12816 | 12 | 27093024 | 20.2 | 32.3 |

### Forward+ all counts

| Count | Arch | Scenario | OK/N | Samples | Frame mean | Frame p50 | Frame p95 | Frame p99 | Avg FPS | CPU mean | Sim mean | CPU render | GPU mean | Draws | Rendered inst | Static d MiB | Video d MiB |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | single | active_only | 3/3 | 20.0 | 151.3 | 151.2 | 151.9 | 151.9 | 6.61 | 63.4 | 54.4 | 8.9 | 148.9 | 3 | 10000 | 65.0 | 29.6 |
| 10000 | single | frozen_no_far | 3/3 | 796.0 | 3.8 | 3.6 | 5.5 | 5.9 | 265.01 | 0.8 | 0.0 | 0.6 | 1.4 | 0 | 0 | 4.2 | 25.5 |
| 10000 | single | frozen_far | 3/3 | 17.0 | 186.4 | 186.3 | 187.7 | 187.7 | 5.37 | 18.0 | 17.1 | 0.7 | 182.9 | 1 | 10000 | 8.2 | 32.3 |
| 10000 | single | mixed | 3/3 | 25.0 | 120.3 | 120.3 | 121.0 | 121.1 | 8.31 | 13.9 | 12.9 | 0.8 | 117.2 | 4 | 6408 | 10.6 | 28.9 |
| 10000 | multi | active_only | 3/3 | 17.0 | 178.7 | 178.6 | 180.3 | 180.3 | 5.60 | 78.7 | 45.9 | 32.7 | 176.1 | 9 | 20000 | 197.0 | 35.2 |
| 10000 | multi | frozen_no_far | 3/3 | 796.0 | 3.8 | 3.7 | 4.7 | 5.7 | 265.25 | 0.7 | 0.0 | 0.6 | 1.4 | 0 | 0 | 4.2 | 25.5 |
| 10000 | multi | frozen_far | 3/3 | 16.0 | 190.2 | 190.6 | 191.6 | 191.6 | 5.26 | 36.5 | 35.4 | 0.6 | 185.7 | 3 | 20000 | 10.8 | 39.0 |
| 10000 | multi | mixed | 3/3 | 25.0 | 122.5 | 122.5 | 123.2 | 123.5 | 8.16 | 23.9 | 21.3 | 2.4 | 119.1 | 12 | 12816 | 20.2 | 32.3 |
| 25000 | single | active_only | 3/3 | 7.0 | 457.7 | 457.7 | 458.3 | 458.3 | 2.18 | 157.0 | 135.2 | 21.6 | 455.2 | 3 | 25000 | 155.8 | 35.1 |
| 25000 | single | frozen_no_far | 3/3 | 797.0 | 3.8 | 3.7 | 5.2 | 5.7 | 265.55 | 0.8 | 0.1 | 0.6 | 1.4 | 0 | 0 | 4.2 | 25.5 |
| 25000 | single | frozen_far | 3/3 | 7.0 | 435.3 | 455.4 | 457.0 | 457.0 | 2.30 | 51.8 | 50.6 | 0.5 | 419.8 | 1 | 25000 | 10.7 | 39.0 |
| 25000 | single | mixed | 3/3 | 11.0 | 294.6 | 294.7 | 296.5 | 296.5 | 3.39 | 50.2 | 47.4 | 2.3 | 291.1 | 4 | 16028 | 17.4 | 32.3 |
| 25000 | multi | active_only | 3/3 | 7.0 | 454.1 | 454.0 | 455.2 | 455.2 | 2.20 | 265.8 | 158.9 | 104.2 | 450.3 | 9 | 50000 | 481.8 | 68.2 |
| 25000 | multi | frozen_no_far | 3/3 | 772.0 | 3.9 | 3.4 | 5.8 | 6.3 | 257.12 | 0.9 | 0.1 | 0.7 | 1.4 | 0 | 0 | 4.2 | 25.5 |
| 25000 | multi | frozen_far | 3/3 | 7.0 | 469.7 | 469.8 | 470.3 | 470.3 | 2.13 | 88.8 | 87.8 | 0.5 | 462.9 | 3 | 50000 | 17.3 | 52.5 |
| 25000 | multi | mixed | 3/3 | 10.0 | 300.5 | 300.5 | 300.9 | 300.9 | 3.33 | 73.0 | 67.0 | 6.2 | 296.0 | 12 | 32056 | 44.5 | 40.4 |
| 50000 | single | active_only | 3/3 | 5.0 | 903.5 | 910.5 | 911.2 | 911.2 | 1.11 | 449.5 | 390.7 | 61.0 | 899.4 | 3 | 50000 | 307.6 | 46.1 |
| 50000 | single | frozen_no_far | 3/3 | 771.0 | 3.9 | 3.3 | 6.1 | 6.9 | 256.66 | 1.0 | 0.2 | 0.6 | 1.4 | 0 | 0 | 3.7 | 25.5 |
| 50000 | single | frozen_far | 3/3 | 5.0 | 940.9 | 940.7 | 941.5 | 941.5 | 1.06 | 105.7 | 104.2 | 0.5 | 968.1 | 1 | 50000 | 16.7 | 52.5 |
| 50000 | single | mixed | 3/3 | 6.0 | 599.1 | 600.0 | 601.1 | 601.1 | 1.67 | 101.0 | 95.6 | 3.2 | 594.0 | 4 | 31831 | 29.8 | 39.0 |
| 50000 | multi | active_only | 3/3 | 5.0 | 914.9 | 903.6 | 968.1 | 968.1 | 1.09 | 579.8 | 338.5 | 232.7 | 896.9 | 9 | 100000 | 959.1 | 112.2 |
| 50000 | multi | frozen_no_far | 3/3 | 739.0 | 4.1 | 3.7 | 6.2 | 6.9 | 246.16 | 1.0 | 0.2 | 0.7 | 1.4 | 0 | 0 | 4.1 | 25.5 |
| 50000 | multi | frozen_far | 3/3 | 5.0 | 937.4 | 937.2 | 940.1 | 940.1 | 1.07 | 185.7 | 184.5 | 0.5 | 981.6 | 3 | 100000 | 29.3 | 79.5 |
| 50000 | multi | mixed | 3/3 | 6.0 | 593.6 | 594.2 | 597.0 | 597.0 | 1.68 | 162.4 | 148.3 | 13.7 | 587.0 | 12 | 63662 | 82.6 | 56.7 |
| 100000 | single | active_only | 3/3 | 5.0 | 1817.5 | 1814.5 | 1834.7 | 1834.7 | 0.55 | 1520.5 | 870.1 | 655.2 | 1831.4 | 3 | 100000 | 609.7 | 68.1 |
| 100000 | single | frozen_no_far | 3/3 | 709.0 | 4.2 | 3.4 | 8.0 | 8.9 | 236.17 | 1.2 | 0.5 | 0.6 | 1.4 | 0 | 0 | 3.6 | 25.5 |
| 100000 | single | frozen_far | 0/3 | - | - | - | - | - | - | - | - | - | - | - | - | - | - |
| 100000 | single | mixed | 3/3 | 5.0 | 1188.6 | 1188.7 | 1191.9 | 1191.9 | 0.84 | 206.9 | 197.7 | 9.0 | 1245.6 | 4 | 63588 | 57.0 | 53.9 |
| 100000 | multi | active_only | 2/3 | 5.0 | 1782.9 | 1778.6 | 1799.7 | 1799.7 | 0.56 | 1974.8 | 608.4 | 1366.2 | 1790.0 | 9 | 200000 | 1914.4 | 200.2 |
| 100000 | multi | frozen_no_far | 3/3 | 732.0 | 4.1 | 3.7 | 8.1 | 8.9 | 243.74 | 1.2 | 0.5 | 0.6 | 1.4 | 0 | 0 | 4.2 | 25.5 |
| 100000 | multi | frozen_far | 0/3 | - | - | - | - | - | - | - | - | - | - | - | - | - | - |
| 100000 | multi | mixed | 3/3 | 5.0 | 1183.4 | 1182.9 | 1185.0 | 1185.0 | 0.85 | 310.7 | 284.9 | 25.2 | 1211.4 | 12 | 127176 | 161.2 | 89.2 |

### Failed and partial Forward+ cells

- **`100000 / single / frozen_far` and `100000 / multi / frozen_far`: 0/3 trials each.** All six processes logged Godot's Vulkan device-loss handler (`finish_lost_device_info`, breadcrumbs ending at `BLIT_PASS`, `VK_EXT_device_fault not available`, "Vulkan device was lost ... driver resetting itself because it was unresponsive for too long (TDR)") and exited `3221225501` (`0xC000001D`) before emitting `[render-json]`. At 50k, the same cells took 0.94 s/frame; doubling to 100k puts the all-far frame near/over the Windows GPU-reset threshold (~2 s), and the 422M-triangle draw is the direct trigger. The failure logs are preserved verbatim in `forward_plus/raw-output.txt`. These cells are **not** reported as zero/invalid values; they are unmeasurable on Forward+ with this GPU at 100k under the controlled 1280x720 settings.
- **`100000 / multi / active_only`: 2/3 valid.** Trial 1 hit the 240 s runner timeout after a host slowdown (setup tick 30.8 s, warm-up 33.6 s, one measurement frame 22.8 s, CPU-frame estimate 65.1 s, `sample count 1 below min 5`); trials 2 and 3 produced 5 samples each (1,764 ms and 1,802 ms means; medians shown). The valid-trial medians still have CPU-frame estimate (1,974.8 ms) slightly above frame mean and GPU mean (~1,790 ms); treat that particular CPU split as approximate and note the 2/3 trial count and 1.91 GiB static delta / 200 MiB video delta.
- All other Forward+ cells: 3/3 valid. 25k cells: 7-11 samples; 50k: 5-6; 100k visible cells: 5; fast `frozen_no_far` cells: ~700-800 samples; 10k visible cells: 16-25. Tail percentiles are therefore sample-limited at the slow extreme and should be read with the sample count.

## 10k backend cross-check

Same 10k scene/scenarios/archetypes, 2 independent trials per cell for Mobile and Compatibility, 3 for Forward+. Values are medians; `GL` = Compatibility via ANGLE/OpenGL ES 3.0 (GPU timer unavailable -> JSON null), `Mobile` = Vulkan Mobile. Full tables including p50/p99/memory are in `summary.md`.

| Backend | Scenario | Arch | OK/N | Frame mean | Frame p95 | Frame p99 | Avg FPS | CPU mean | Sim mean | CPU render | GPU mean | Draws | Rendered inst | MM layers | MM inst | Static d MiB | Video d MiB |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| forward_plus | active_only | single | 3/3 | 151.3 | 151.9 | 151.9 | 6.61 | 63.4 | 54.4 | 8.9 | 148.9 | 3 | 10000 | 0 | 0 | 65.0 | 29.6 |
| forward_plus | active_only | multi | 3/3 | 178.7 | 180.3 | 180.3 | 5.60 | 78.7 | 45.9 | 32.7 | 176.1 | 9 | 20000 | 0 | 0 | 197.0 | 35.2 |
| forward_plus | frozen_no_far | single | 3/3 | 3.8 | 5.5 | 5.9 | 265.01 | 0.8 | 0.0 | 0.6 | 1.4 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| forward_plus | frozen_no_far | multi | 3/3 | 3.8 | 4.7 | 5.7 | 265.25 | 0.7 | 0.0 | 0.6 | 1.4 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| forward_plus | frozen_far | single | 3/3 | 186.4 | 187.7 | 187.7 | 5.37 | 18.0 | 17.1 | 0.7 | 182.9 | 1 | 10000 | 1 | 10000 | 8.2 | 32.3 |
| forward_plus | frozen_far | multi | 3/3 | 190.2 | 191.6 | 191.6 | 5.26 | 36.5 | 35.4 | 0.6 | 185.7 | 3 | 20000 | 2 | 20000 | 10.8 | 39.0 |
| forward_plus | mixed | single | 3/3 | 120.3 | 121.0 | 121.1 | 8.31 | 13.9 | 12.9 | 0.8 | 117.2 | 4 | 6408 | 1 | 5716 | 10.6 | 28.9 |
| forward_plus | mixed | multi | 3/3 | 122.5 | 123.2 | 123.5 | 8.16 | 23.9 | 21.3 | 2.4 | 119.1 | 12 | 12816 | 2 | 11432 | 20.2 | 32.3 |
| mobile | active_only | single | 2/2 | 95.0 | 95.6 | 100.2 | 10.53 | 39.0 | 25.4 | 13.5 | 92.5 | 10000 | 10000 | 0 | 0 | 67.7 | 15.7 |
| mobile | active_only | multi | 2/2 | 130.7 | 146.6 | 177.1 | 7.65 | 112.8 | 39.8 | 72.9 | 92.8 | 20000 | 20000 | 0 | 0 | 205.6 | 22.7 |
| mobile | frozen_no_far | single | 2/2 | 3.1 | 3.4 | 4.1 | 325.13 | 0.4 | 0.0 | 0.3 | 0.9 | 0 | 0 | 0 | 0 | 4.1 | 10.5 |
| mobile | frozen_no_far | multi | 2/2 | 3.9 | 5.8 | 6.3 | 259.59 | 0.7 | 0.0 | 0.5 | 0.9 | 0 | 0 | 0 | 0 | 4.1 | 10.5 |
| mobile | frozen_far | single | 2/2 | 101.5 | 102.1 | 102.2 | 9.86 | 7.2 | 6.9 | 0.2 | 98.1 | 1 | 10000 | 1 | 10000 | 8.2 | 16.5 |
| mobile | frozen_far | multi | 2/2 | 100.7 | 101.8 | 102.0 | 9.93 | 25.2 | 24.5 | 0.5 | 96.5 | 2 | 20000 | 2 | 20000 | 11.2 | 22.5 |
| mobile | mixed | single | 2/2 | 71.0 | 71.4 | 71.6 | 14.17 | 9.5 | 7.8 | 1.5 | 68.1 | 693 | 6408 | 1 | 5716 | 10.7 | 12.5 |
| mobile | mixed | multi | 2/2 | 66.6 | 71.4 | 72.5 | 15.03 | 17.1 | 11.8 | 5.2 | 63.3 | 1386 | 12816 | 2 | 11432 | 20.5 | 15.0 |
| gl_compatibility | active_only | single | 2/2 | 165.8 | 224.0 | 224.0 | 6.07 | 163.6 | 58.6 | 104.9 | unavailable | 10000 | 10000 | 0 | 0 | 64.7 | 0.3 |
| gl_compatibility | active_only | multi | 2/2 | 397.7 | 462.3 | 462.3 | 2.54 | 395.2 | 55.1 | 339.9 | unavailable | 30000 | 20000 | 0 | 0 | 196.9 | 0.3 |
| gl_compatibility | frozen_no_far | single | 2/2 | 4.8 | 6.5 | 7.7 | 210.10 | 0.8 | 0.1 | 0.7 | unavailable | 0 | 0 | 0 | 0 | 3.4 | 0.3 |
| gl_compatibility | frozen_no_far | multi | 2/2 | 5.6 | 8.8 | 10.7 | 179.59 | 1.0 | 0.1 | 0.8 | unavailable | 0 | 0 | 0 | 0 | 3.7 | 0.3 |
| gl_compatibility | frozen_far | single | 2/2 | 160.9 | 175.3 | 175.3 | 6.23 | 156.9 | 156.1 | 0.7 | unavailable | 1 | 10000 | 1 | 10000 | 7.3 | 1.0 |
| gl_compatibility | frozen_far | multi | 2/2 | 153.0 | 158.7 | 158.7 | 6.54 | 149.8 | 148.7 | 0.9 | unavailable | 3 | 20000 | 2 | 20000 | 10.3 | 1.8 |
| gl_compatibility | mixed | single | 2/2 | 107.9 | 113.7 | 118.8 | 9.27 | 58.5 | 51.5 | 6.9 | unavailable | 693 | 6408 | 1 | 5716 | 9.9 | 0.6 |
| gl_compatibility | mixed | multi | 2/2 | 92.7 | 99.4 | 105.9 | 10.79 | 74.2 | 53.2 | 20.8 | unavailable | 2079 | 12816 | 2 | 11432 | 19.9 | 1.0 |

### Mobile 100k far-only fallback (Forward+ TDR cells)

Same controlled scene/settings on Mobile Vulkan, 3 independent trials each, 5 samples per trial; this is a fallback measurement for the two Forward+ cells that hit TDR (not a Forward+ retry):

| Arch | OK/N | Samples | Frame mean | Frame p50 | Frame p95 | Frame p99 | Avg FPS | 1% low | CPU mean | Sim mean | CPU render | GPU mean | GPU p95 | Draws | Rendered inst | MM layers | MM inst | Static d MiB | Video d MiB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 3/3 | 5.0 | 1181.1 | 1172.3 | 1198.8 | 1198.8 | 0.85 | 0.83 | 165.6 | 165.1 | 0.37 | 1155.6 | 1184.9 | 1 | 100000 | 1 | 100000 | 29.2 | 64.5 |
| multi | 3/3 | 5.0 | 1213.1 | 1223.4 | 1227.1 | 1227.1 | 0.82 | 0.81 | 330.1 | 329.5 | 0.39 | 1225.0 | 1367.5 | 2 | 200000 | 2 | 200000 | 53.2 | 118.5 |

## Bottleneck analysis

### GPU vs CPU

- **Forward+ is strongly GPU-bound for every visible population** at 10k-100k except when the active node count is extreme, where CPU work also becomes large. At 10k, GPU mean is 117-186 ms vs CPU 14-79 ms; frame means are 120-190 ms. At 100k mixed single, frame mean is 1,188.6 ms, GPU 1,245.6 ms and CPU 206.9 ms (~17% of frame). At 100k active-only single, GPU 1,831.4 ms and CPU 1,520.5 ms: both are close to saturation (CPU simulation 870.1 ms + CPU render submission 655.2 ms); at 100k active multi the two valid trials have GPU ~1,790 ms and CPU estimate ~1,975 ms (see sample caveat).
- **The GPU cost is dominated by full-detail source geometry, not by MultiMesh layer count.** The single Wanderer sphere is 4,224 triangles and is drawn unchanged for every far instance. 10k x 4,224 = 42.24M visible primitives/frame; 100k = 422.4M primitives/frame. Frame time tracks visible triangle count closely: at 10k Forward+ single, active-only 151.3 ms and frozen_far 186.4 ms both render 42.24M primitives; mixed renders 27.07M (6,408 visible entities) and takes 120.3 ms. At 25k/50k the single-mesh frozen-far frame rises 186.4 -> 435.3 -> 940.9 ms with 42.24M -> 105.6M -> 211.2M primitives. A 100k full-far frame is ~422M triangles; Forward+ hits the Windows GPU-reset/TDR threshold while Mobile completes the same geometry at 1.18-1.21 s/frame.
- **`frozen_no_far` is an engine-baseline control:** with 0 rendered instances/draw calls, Forward+ frame mean is ~3.8-4.2 ms (~236-265 fps) at all counts, CPU 0.7-1.2 ms and GPU 1.4 ms. The simulation cost of 100k invisible frozen entities is small; the cost comes from visible geometry. MultiMesh/far rendering saves enormous memory and node/CPU setup versus active nodes, but at 100k full-field far visuals the GPU cannot draw 422M full-detail triangles in real time on this GPU.
- **MultiMesh far path vs active nodes at identical triangle count (10k single, Forward+):** frozen-far uses 8.2 MiB static delta vs 65.0 MiB active-only (~7.9x less), 1 draw vs 3, and 18.0 ms CPU vs 63.4 ms, while frame is 186.4 ms vs 151.3 ms (+23%, GPU 182.9 vs 148.9 ms). That is a GPU-path difference on this old AMD driver/renderer for the same primitive count; the far path is not "free", and its geometry must be simplified to scale.
- **CPU simulation vs CPU render split:** In Forward+ far-only/mixed, simulation dominates CPU (e.g. 100k mixed single: sim 197.7 ms, render 9.0 ms; far layer transforms/bounds/upload and manager scans dominate). In active-only, render submission is a larger share (100k single: CPU render 655.2 ms; 50k multi: 232.7 ms) and active-node counts also make the manager's per-tick active scan/transition work expensive (100k active single sim 870.1 ms/frame at 4 ticks/frame cap). In GL Compatibility, the simulation CPU term for far-only is ~150-156 ms/frame vs 18-36 ms on Forward+ and ~7-25 ms on Mobile for the same counts/scenario; because ticks include MultiMesh `set_buffer`/upload calls, the GL compatibility path appears to make those rendering-server calls sync/block expensively. GPU time is unavailable there, but CPU alone nearly equals frame time, making that configuration CPU-submission-bound. Do not conflate headless tick cost with windowed tick cost in backends where upload calls synchronize.
- **Host noise/tails:** this shared 2-core laptop produced visible trial spread and outliers, e.g. 50k frozen_far GPU p95 1,104 ms vs mean 968 ms, 100k mixed single GPU p95 1,499 ms vs mean 1,246 ms, a 100k active multi trial that timed out at 241 s under host slowdown, and 10k active multi trial p95s up to 177 ms on Mobile. The medians and large effects (2-10x scaling, GPU-bound dominance) are robust; small differences (<~5-10%) are not reliable. Trials at 50k/100k have 5 samples, so their p95/p99/max are effectively worst-of-5 and not a stable distribution tail. Raw per-trial values are in `summary.json`.

### Multi-mesh rendering (required investigation)

At 10k Forward+ comparing identical entity counts/positions:

| Metric | Single | Multi | Multi change |
|---|---:|---:|---|
| frozen_far frame mean / CPU mean / GPU mean / draws | 186.4 / 18.0 / 182.9 ms / 1 | 190.2 / 36.5 / 185.7 ms / 3 | +2.0% frame, +102% CPU, +1.5% GPU, 3x draws |
| frozen_far rendered instances / MM layers / MM instances | 10,000 / 1 / 10,000 | 20,000 / 2 / 20,000 | 2x instances, 2 layers |
| mixed frame mean / CPU mean / GPU mean / draws | 120.3 / 13.9 / 117.2 ms / 4 | 122.5 / 23.9 / 119.1 ms / 12 | +1.8% frame, +72% CPU, +1.6% GPU, 3x draws |
| mixed rendered instances / visible MM instances | 6,408 / 5,716 | 12,816 / 11,432 | 2x per-layer instances |
| active_only frame mean / CPU mean / GPU mean / draws | 151.3 / 63.4 / 148.9 ms / 3 | 178.7 / 78.7 / 176.1 ms / 9 | +18% frame, +24% CPU, +18% GPU, 3x draws |
| active_only rendered mesh instances / static delta | 10,000 / 65.0 MiB | 20,000 / 197.0 MiB | 2x meshes, 3.0x static memory |

- **Draw calls:** one MultiMesh layer is not one draw call. The multi far-only archetype has 2 layers but **3 Forward+ / Compatibility draws** (sphere 1 surface + quad 2 surfaces; primitives = 42,280,000). Forward+ also batches identical MeshInstance3D nodes: 10,000 single active nodes are 3 draws (9 for multi), while `RENDER_TOTAL_DRAW_CALLS_IN_FRAME` on Mobile reports 10,000 / 20,000 and Compatibility reports 10,000 / 30,000 for the same active-only cells. For mixed 10k, Forward+ 4/12 draws vs Mobile 693/1,386 vs Compatibility 693/2,079. Mobile reports 2 draws for the 2-layer far-only multi cell while primitives match the 3-surface geometry; its raw counter is layer/object-oriented there, whereas Forward+/Compatibility expose surface-level counts. Treat these as backend-reported counters and use rendered instances + primitives for geometry accounting.
- **GPU time:** extra mesh layers do not materially slow GPU frame time in mixed/far-only cases (GPU +1.5-1.6%) because the layered quad is tiny (4 triangles/entity) and the shared sphere geometry dominates; the added triangle load is only 40k primitives in 10k far-only (42.24M -> 42.28M). In active-only multi, each entity also creates a second visible MeshInstance node and a hidden nested mesh, adding draw/scene processing and memory; frame rose +18% in Forward+ and +38% on Mobile (95.0 -> 130.7 ms with GPU flat at ~92.8 ms and CPU render submission 13.5 -> 72.9 ms for 20,000 draws). Compatibility active-only multi was 2.4x slower (165.8 -> 397.7 ms) with CPU render 104.9 -> 339.9 ms for 30,000 per-surface draws. CPU rendering submission and memory, not GPU fill rate, are where multi-mesh layering hurts most outside Forward+ batching.
- **CPU:** multi-mesh doubles the per-tick far-layer transform/bounds/upload work (simulation mean 17.1 -> 35.4 ms frozen-far; 12.9 -> 21.3 ms mixed) and doubles the per-layer MultiMesh buffers/instances (video delta +6.7 MiB frozen-far; MM instances 2x; static +2.6 / +9.6 MiB frozen-far / mixed). At 100k Mobile frozen-far, simulation CPU doubles (165.1 -> 329.5 ms) and video delta rises 64.5 -> 118.5 MiB for a +2.7% frame change because GPU is ~1.2 s. On Forward+/Mobile, multi's extra CPU work is hidden under GPU time until frames are CPU-bound; on Compatibility it is already visible as frame cost.
- **Frame-time stability:** medians are tight (p95 ≈ p50) in static cells; 10k active multi trial 1 on Mobile had a wider tail (mean 130.7, p95 146.6, p99 177.1 ms). No multi-specific instability pattern survived across trials; the dominant variability is host contention and sample count.

## Is spatial chunking justified?

**Not as the next step.** These measurements show a GPU-bound visible workload where every visible entity contributes full source geometry; at 100k full-far the GPU cannot complete ~422M primitives within the TDR window on Forward+ (and is ~1.2 s on Mobile), while spatial chunking does not reduce triangle cost for instances that remain on screen. The current camera frames the whole 1000x1000 field and all active/far entities are in view; chunking would only help by skipping chunks outside the frustum or avoiding per-tick band updates/collection for spatially distant groups. The per-tick extra CPU cost of a second mesh layer (10k: 18 -> 36 ms in an 186 ms frame) is well below GPU time, and CPU far collection/transform cost is linear but still not the limiting factor for frame rate in Forward+. Optimize geometry and far update strategy first; revisit spatial chunking/indexing later if a target scene has a large off-screen fraction or if far-band update CPU becomes dominant after mesh simplification. No chunking/index/multithreading/renderer replacement was implemented here.

## Should the current far-visual architecture be retained?

**Yes, retain the one-MultiMeshInstance3D-per-visible-mesh-layer architecture for now**, with measured caveats:

1. It is dramatically lighter than per-entity nodes for distance populations: at 10k single Forward+, frozen-far uses 8.2 vs 65.0 MiB static delta, 1 vs 3 backend draws, and 18.0 vs 63.4 ms CPU; 100k far counts remain feasible in memory (Mobile 100k far-only: 29.2 MiB static / 64.5 MiB video single, 53.2 / 118.5 MiB multi).
2. The layer system correctly preserves nested transforms/materials and skips hidden meshes across all three renderers (0 differing pixels, exact primitives, per-layer bounds verified). Extra layers increase draw calls and CPU/memory, but GPU frame cost is near-flat for the small layered mesh.
3. The dominant performance problem is **drawing the full-detail source mesh for every far instance** (4,224-triangle sphere at 100k instances = 422M triangles/frame) and the **full-capacity far collect/transform/bounds/upload + `set_buffer` per tick** (especially with multiple layers or GL Compatibility). Those are optimization targets for a later phase, not reasons to replace MultiMesh layering blindly. The multi-mesh layer architecture is fine for transform/material fidelity; it needs cheaper source geometry and cheaper updates.

## Before/after comparisons

There are no performance before/after numbers to claim from this phase: **no optimization or extension source code changed**, so before/after code-performance comparisons do not apply. The applicable comparisons are the controlled configuration comparisons above (active-only vs frozen-no-far vs frozen-far vs mixed; single-mesh vs multi-mesh; Forward+ vs Mobile vs Compatibility). The existing headless CPU baseline report (`docs/benchmark-baseline-2026-12-18.md`) remains the CPU-only reference; rendered frame numbers here are not directly comparable to headless forced-tick CPU timings.

## Raw data and reproducibility

All raw outputs, parsed per-run JSON, verification outputs and the consolidated summary are committed under `docs/evidence/2026-12-18-rendered-benchmark/`:

- [`summary.md`](evidence/2026-12-18-rendered-benchmark/summary.md) and [`summary.json`](evidence/2026-12-18-rendered-benchmark/summary.json): consolidated timing/count/memory tables; JSON includes per-trial values/ranges, environment/settings, failed-run details and warnings.
- `forward_plus/raw-output.txt` (96 raw process outputs including the six Vulkan TDR crash logs), `forward_plus/runs.jsonl`, `forward_plus/verify-output.txt`, `forward_plus/run-set.json`.
- `mobile_10k/` and `gl_compatibility_10k/` (16 runs each), `mobile_100k_frozen_far/` (6 runs), with the same raw/parsed/verification files. `mobile_100k_frozen_far` reused the Mobile verification preflight from `mobile_10k` (`--skip-verify`).
- Benchmarks were run sequentially, one fresh Godot process per trial. The Forward+ matrix was interrupted once by a host restart when 29/96 runs had completed; the runner resumed from the persisted state (`--resume`) with the same benchmark commit, skipping the 29 completed valid runs and preserving the original raw file.

## Recommended next engineering phase

**Phase 2B: profiling-driven far-visual optimization, starting with far geometry and update cost rather than spatial chunking:**

1. **Far-visual mesh simplification/LOD (highest GPU leverage).** Provide or generate a reduced-triangle far proxy per visible mesh layer, with parity/correctness checks for transforms, materials and bounds. The current far path renders full source geometry (4,224 triangles per sphere) at every distance; at 100k far entities this is 422M primitives and trips Forward+ TDR on this GPU. This should be the first optimization measured against these exact scenarios.
2. **Reduce per-tick far update/upload CPU, especially multi-layer and Compatibility.** Measure far collect/transform/bounds/upload separately (stage profiler exists), evaluate throttled/dirty updates and lower-overhead per-layer buffer submission; the windowed Compatibility sim/upload cost and the 2x multi-layer CPU cost are clear targets. Keep correctness checks (visible instance counts, bounds, materials) around any change.
3. **Re-evaluate spatial chunking/indexing after those two changes**, using representative camera visibility fractions and target hardware; the current all-visible benchmark does not justify it first. Also avoid adding multithreading/Rayon until measurement shows post-optimization CPU remains a bottleneck.
4. Re-run this benchmark matrix (including Mobile/Compatibility cross-checks and the Mobile 100k fallback) and record before/after numbers for the optimization phase; no optimization was applied in Phase 2A.

## Phase 2B follow-up (2026-12-19)

Authored far-visual proxies and the source-vs-proxy remeasurement (including source/proxy parity and updated benchmark tooling) are documented in [far-visual-proxies-2026-12-19.md](far-visual-proxies-2026-12-19.md), with raw evidence in [evidence/2026-12-19-far-visual-proxies/](evidence/2026-12-19-far-visual-proxies/summary.md). The Phase 2A tables above remain the source-mesh baseline.
