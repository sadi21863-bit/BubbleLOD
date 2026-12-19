# Authored far-visual proxy meshes and source-vs-proxy rendered benchmark (2026-12-19, Phase 2B-1/2B-2)

This report records the Phase 2B-1 implementation of optional authored far-visual proxy meshes and the Phase 2B-2 source-vs-proxy rendered remeasurement. It is measurement and correctness work only: no renderer replacement, automatic runtime decimation, new ECS, spatial chunking/indexing, multithreading, or upload optimization was added. Phase 2B-3 (upload optimization / spatial chunking) is not started.

Starting commit: `5f7a73a848a6a37f46dfbc7bbb4a760c224fdf2f` (Phase 2A complete, pushed).
Implementation commits: `67fdc55` (proxy API/runtime/tests/parity) and `5d34d0c` (benchmark tooling; the measured benchmark commit is `5d34d0cf4262c306b0bd20258d9556b25724711d`).

## 1. Summary

- `register_archetype()` gained an optional fourth `far_proxies: Dictionary = {}` argument. Existing 3-argument calls and no-proxy archetypes are unchanged in behavior and save format.
- Authored proxies replace only far-band layers. Active/restored entities always instantiate the original archetype scene. Missing mappings fall back to the source mesh per layer.
- Validation is strict and atomic: relative `NodePath` keys only (`.` allowed for a root mesh), no `..`/absolute/subname keys, only visible eligible static source layers, no duplicate aliases resolving to one layer, exact non-zero source surface count match, and finite/non-negative/meaningful proxy AABBs (zero-thickness planar geometry accepted). Invalid data aborts registration with an `ERR_PRINT` and no partial registration or runtime mutation.
- Source `MeshInstance3D.get_active_material(i)` values are authoritative per surface, including `null`. Mappings with matching active materials reuse the target mesh; a shared valid material uses layer `material_override`; differing per-surface materials or a source-null material against embedded proxy material bake/clear onto a private proxy duplicate without mutating the authored proxy. Source `material_overlay` is preserved and final bounds come from the final rendered mesh AABB.
- Verification passed:
  - Headless T1-T27: **205/205 checks, 0 failures** on Godot 4.7.2 (cpp and hybrid debug), 4.6-stable, and 4.8-stable.
  - T27 added **38 checks** covering proxies, transitions, materials, null clearing, overlays, bounds, validation rollback, normalized re-registration, and save/load.
  - Windowed proxy parity (`far_proxy_parity.gd`): **7/7 cases x 3 backends**, **0/921,600 differing pixels** on every case/backend, plus 7/7 on Forward+ with Godot 4.6 and 4.8.
  - Windowed source parity (`rendered_benchmark.gd --verify-only`): **4/4 cases x 3 backends**, **0/921,600 differing pixels**; the existing `far_visual_parity.gd` was left unchanged and passes its documented OpenGL/Compatibility run.
  - cpp/hybrid determinism hashes match: `-5838515512877347396`.
- Rendered Forward+ matrix: **144 runs** (10k/25k/50k x single/multi x four scenarios x 3 trials x source/proxy), **0 failures**, all 48 cells 3/3 valid; every proxy cell was verified as rendering the proxy mesh/layer, not the source mesh. Mobile and Compatibility 10k cross-checks added **64 runs**, 0 failures.
- Triangle reduction (reported separately from speedup): single source 4,224 -> proxy 80 triangles (**52.8x**, 98.1% fewer); multi source 4,228 -> proxy 82 (**51.6x**, 98.1% fewer).
- Measured Forward+ frozen-far frame-mean reductions: single 94.8% / 96.9% / 96.7% and multi 95.5% / 96.3% / 81.2% at 10k / 25k / 50k. Mixed: single 83.4% / 87.7% / 85.7% and multi 86.1% / 87.4% / 83.2%. Active-only and frozen-no-far geometry/counts are unchanged; proxy configuration does not alter active rendering. At 50k multi frozen-far the bottleneck shifted to CPU far-layer updates/upload (142 ms CPU process vs 22 ms GPU mean), which is the natural Phase 2B-3 target.

## 2. API, compatibility, and design decisions

### Registration contract

`register_archetype(name: StringName, scene: PackedScene, pool_size: int, far_proxies: Dictionary = {}) -> void`

- The optional dictionary maps strict relative `NodePath` keys (resolved against the fresh probe instance's archetype root; `NodePath(".")` for a root `MeshInstance3D`) to non-null authored `Mesh` resources.
- Each key must resolve to a visible eligible static source `MeshInstance3D` layer in the probe scene. Hidden meshes/subtrees, groups, non-mesh nodes, unknown paths, empty/absolute paths, `..` traversal, subnames, non-`NodePath` keys, null/non-Mesh values, and two aliases that resolve to the same source layer are rejected before the archetype name is committed.
- The proxy must have the same non-zero surface count as the source mesh. Bounds validation accepts zero-thickness planar proxies but requires finite position/size, non-negative size components, and at least one axis with extent > `0.0001`.
- The probe's `FarLayer` records the canonical source path and original proxy `Ref<Mesh>`. Re-registering the same scene resource with a normalized-equivalent mapping (same resolved layer -> proxy resource identity regardless of dictionary order or equivalent path aliases) is an idempotent no-op that ignores `pool_size` and leaves runtime layers untouched. Same scene with a different/missing mapping, or a different scene, is rejected with a diagnostic and no state mutation. No-proxy 3-argument registration keeps its old idempotent behavior.

### Far-layer runtime rules

- Active and restored nodes always use the original scene mesh/material setup. Only far MultiMesh layers use mapped proxies; unmapped layers fall back to source geometry.
- Per-surface active materials are resolved from the source instance (`get_active_material(i)`), including `null`, and applied to the final target mesh/layer:
  - target surface materials already equal source active materials -> reuse target mesh;
  - all source surfaces resolve to one valid material -> reuse target mesh with layer `material_override`;
  - differing per-surface materials, or source-all-null against proxy embedded materials -> duplicate target mesh and set every active material, including clearing null slots; authored proxy and source resources are never mutated.
- `material_overlay` is copied from the source `MeshInstance3D`. `local_bounds` is the final rendered mesh `get_aabb()`; existing transformed conservative bounds logic is unchanged and is validated against proxy geometry (including nested transforms, non-uniform scale, and rotation).
- Proxy configuration is registration-time visual state and is not serialized in save snapshots. Version 2 save format is unchanged; a snapshot saves archetype names/slots and loads with whichever proxy configuration is registered on the loading manager. T27 verifies loading the same snapshot both with proxies and with a no-proxy fallback.

### Five Phase 2B-0 refinements verified

1. **Idempotence/rejection matrix:** T27 registers with reordered equivalent proxies (idempotent, no layer rebuild), rejects a different proxy resource, missing proxy dict, and different scene without mutating existing layers/pool state, and keeps no-proxy idempotence while rejecting adding proxies later.
2. **Strict path matching:** T27 exercises relative `.` root mapping, nested path resolution, `./` duplicate alias rejection, `..`/absolute/subname/empty/non-NodePath/unknown/hidden/non-mesh/null/non-Mesh/surface-mismatch/zero-surface/invalid-bounds cases; rejected names remain reusable.
3. **Material authority including null:** T27 verifies per-surface source materials are baked onto a private proxy copy while the authored proxy keeps its own embedded materials; the null-material case verifies the final far mesh has `surface_get_material(0) == null` while the authored proxy remains non-null. Windowed `null_material_proxy` parity renders reference and far identically (coverage 76,242 pixels, 0 differing pixels). `material_overlay` is verified both in T27 and windowed parity.
4. **Bounds validation + transformed bounds:** `BadBoundsMesh` tests reject non-finite and negative-size AABBs; zero-thickness planar proxy is accepted; T27 custom bounds enclose transformed proxy corners for single, nested, multi-child, root and null-material cases; windowed parity checks far custom AABBs contain transformed proxy geometry.
5. **Primitive accounting + proxy proof:** `rendered_benchmark.gd` computes expected counts from each surface's primitive type and array/index element count instead of assuming `get_faces()/3` (ArrayMesh primitive type is read directly; built-in PrimitiveMesh subclasses generate triangle-list surfaces; unknown custom meshes fall back to triangle-list semantics and are cross-checked against real renderer counters every frame). Every frame checks `Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME` and `RenderingServer` primitives equal exact expected active + far geometry. Each far layer records its mesh ID/surfaces/primitives; proxy cells must have layer mesh ID != source mesh ID, matching proxy surface/primitive counts, and configured == verified proxy layers (1 single / 2 multi). All proxy cells passed (48/48 Forward+; 32/32 across Mobile/Compatibility cross-checks).

## 3. Files changed

Implementation (`67fdc55`):
- `src/bubble_lod_manager.h`, `src/bubble_lod_manager.cpp` - optional `far_proxies`, validation, material/bounds rules, normalized re-registration.
- `demo/test/far_proxy_cases.gd` - authored proxy fixtures, benchmark proxy maps, invalid-bounds helper meshes.
- `demo/test/far_proxy_parity.gd` - separate windowed proxy-reference pixel/transform/material/bounds verification.
- `demo/test/run_tests.gd` - T27 headless coverage (38 checks; suite 205 total).
- `doc_classes/BubbleLODManager.xml`, `docs/api.md`, `docs/architecture.md` - API and behavior docs.

Benchmark tooling (`5d34d0c`):
- `demo/test/rendered_benchmark.gd` - `--far-geometry=source|proxy`, general primitive accounting, proxy layer verification, registration/setup timing fields.
- `tools/run_rendered_benchmark.py`, `tools/summarize_rendered_benchmark.py` - far-geometry metadata, per-trial ranges, combined backend summaries.

Documentation/evidence (final docs commit):
- `docs/far-visual-proxies-2026-12-19.md` (this report), `docs/performance.md`, `README.md`, `CHANGELOG.md`, `docs/publishing.md`, `docs/rendered-benchmark-2026-12-18.md` (Phase 2B follow-up link), and `docs/evidence/2026-12-19-far-visual-proxies/` (raw runs, summaries, verification logs, recheck).

## 4. Correctness verification

### Headless suite

| Run | Result |
|---|---|
| Godot 4.7.2-stable, cpp template_debug, MinGW-w64 GCC 16.2.0 | `TESTS PASS (0 failures)` - 205 [PASS] lines (38 T27) |
| Godot 4.7.2-stable, hybrid template_debug (Rust 1.99.1 GNU + MinGW) | `TESTS PASS (0 failures)` - 205 [PASS] lines |
| Godot 4.6-stable, cpp build | `TESTS PASS (0 failures)` - 205 [PASS] lines |
| Godot 4.8-stable, cpp build | `TESTS PASS (0 failures)` - 205 [PASS] lines |

Determinism (`determinism.gd`, 1,000 entities x 10,000 ticks): cpp and hybrid both produce hash `-5838515512877347396`. Raw logs are in `docs/evidence/2026-12-19-far-visual-proxies/verification/`.

### Windowed source and proxy parity

Source-mesh parity (`rendered_benchmark.gd --verify-only`, four cases: single, multi, nested_transform, large_offset_bounds) passed **4/4 with 0/921,600 differing pixels, max_delta=0** on Forward+ (Vulkan, AMD Radeon R5 M330), Mobile (Vulkan), and Compatibility (OpenGL ES 3.0 via ANGLE). The pre-existing `far_visual_parity.gd` was not modified; its documented OpenGL invocation passes 3/3 (0/172,800 differing pixels). It assumes RGBA8, so Vulkan source parity is covered by `rendered_benchmark.gd --verify-only` rather than changing the existing parity script.

Proxy-specific parity (`far_proxy_parity.gd`) passed **7/7 cases** with 0/921,600 differing pixels and `max_delta=0` on Forward+, Mobile and Compatibility under Godot 4.7.2, and on Forward+ under Godot 4.6 and 4.8. Every case also passed transform, custom-AABB, material, overlay and proxy-use checks:

| Case | Coverage (reference=far) | Bad pixels |
|---|---:|---:|
| single_proxy | 109,114 | 0 / 921,600 |
| nested_proxy | 26,141 | 0 / 921,600 |
| multi_proxy | 18,314 | 0 / 921,600 |
| partial_proxy | 19,310 | 0 / 921,600 |
| root_proxy | 119,858 | 0 / 921,600 |
| overlay_proxy | 129,576 | 0 / 921,600 |
| null_material_proxy | 76,242 | 0 / 921,600 |

## 5. Rendered benchmark setup and evidence

- **Machine/backend:** Windows 10 19045, AMD A9-9420 (2 cores/2 threads), AMD Radeon R5 M330, Godot 4.7.2-stable console, Vulkan 1.2.170 Forward+ primary; Mobile Vulkan and OpenGL ES 3.0 Compatibility cross-checks. 1280x720 window, VSync off, max_fps 0, MSAA off, TAA/SSAO/SSIL/SDFGI/glow/fog off, shadowless sun; controlled 1000x1000 field/camera as in the Phase 2A benchmark. All benchmark metadata and per-trial values are in `summary.json` and each run directory's `runs.jsonl` / `raw-output.txt` / `run-set.json`.
- **Trials:** Forward+ 3 independent fresh-process trials per cell (48 cells x 3 = 144 runs); Mobile and Compatibility 2 trials per 10k cell (32 runs per backend, 64 total). Source and proxy modes use the same scenes, camera, radii, warm-up (1.5 s), target duration (3.0 s), minimum samples (5), max duration (15 s), and 240/300 s process timeout. A targeted alternating 12-run recheck for the 25k active-only host-throttling anomaly is in `active_only_25k_recheck/`.
- **Geometry:**

| Archetype | Source geometry (per entity) | Source primitives/entity | Authored proxy (per entity) | Proxy primitives/entity | Primitive reduction |
|---|---|---:|---|---:|---:|
| single | Wanderer.tscn root SphereMesh, 1 surface | 4,224 | 8x4 low-poly SphereMesh, 1 surface | 80 | 52.8x (98.1%) |
| multi | SphereMesh (4,224) + two-surface quad mesh (4) | 4,228 | low-poly SphereMesh (80) + two triangle surfaces (2) | 82 | 51.6x (98.1%) |

- **Scenarios and exact geometry assertions:** `active_only` renders all entities from source meshes; `frozen_no_far` renders no geometry; `frozen_far` renders every entity in far MultiMesh layers; `mixed` renders 692 active/5,716 far at 10k, 1,790/14,238 at 25k, 3,523/28,308 at 50k. Hidden scene meshes are skipped; multi has 2 visible far layers and renders 2 instances per far entity. At 10k frozen-far, actual vs expected primitives are 42,240,000 vs 800,000 (single source/proxy) and 42,280,000 vs 820,000 (multi source/proxy); at 50k frozen-far, 211,200,000 vs 4,000,000 (single) and 211,400,000 vs 4,100,000 (multi). Every measured frame matched exactly; proxy cells passed layer-mesh/surface/primitive verification.
- **Metrics:** frame interval mean/p50/p95/p99/max, avg FPS = 1000/mean, 1% low FPS; CPU process (scene process to pre-draw, including benchmark simulation ticks), CPU render submission (viewport measured CPU render time), GPU viewport mean/p95 where exposed; draw calls and primitives from engine renderer counters; validated visible active/rendered instances, MultiMesh layers/instances; static/video memory deltas versus before world creation; registration (`register_ms`) and setup total (`setup_total_ms`, including scene/world creation, registration, spawning and first setup tick). GPU timing is unavailable on Compatibility (JSON null, never zero).

## 6. Forward+ results

Complete per-trial medians/ranges for all metrics are in `docs/evidence/2026-12-19-far-visual-proxies/summary.json` and the full 80-cell table is in `summary.md`. Tables below show medians with trial ranges for key timing fields; "source"/"proxy" geometry labels are explicit.

### 6.1 Frozen-far frame timing (Forward+)

| Count | Archetype | Geometry | Samples (median [range]) | Frame mean ms (median [range]) | p50 | p95 | p99 | Max | Avg FPS | 1% low FPS | CPU process ms | CPU render ms | GPU mean ms | GPU p95 ms |

|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|

| 10000 | single | source | 20.0 [20.0-20.0] | 155.00 [154.80-155.11] | 154.11 [154.03-154.23] | 175.49 [167.83-177.24] | 175.49 [167.83-177.24] | 175.49 [167.83-177.24] | 6.45 [6.45-6.46] | 5.70 [5.64-5.96] | 15.07 [12.45-17.81] | 0.47 [0.36-0.59] | 150.61 [150.54-150.61] | 150.89 [150.74-150.92] |

| 10000 | single | proxy | 371.0 [371.0-372.0] | 8.09 [8.08-8.09] | 8.04 [8.03-8.07] | 8.47 [8.47-8.53] | 8.70 [8.61-8.81] | 17.30 [16.76-17.34] | 123.60 [123.56-123.70] | 85.48 [83.78-85.53] | 1.12 [1.06-1.17] | 0.59 [0.57-0.60] | 5.55 [5.55-5.55] | 5.57 [5.57-5.57] |

| 10000 | multi | source | 17.0 [17.0-17.0] | 184.57 [178.64-184.77] | 182.54 [182.35-182.92] | 218.42 [189.51-221.99] | 218.42 [189.51-221.99] | 218.42 [189.51-221.99] | 5.42 [5.41-5.60] | 4.58 [4.50-5.28] | 26.93 [26.73-27.22] | 0.47 [0.46-0.48] | 176.33 [170.34-176.45] | 179.54 [178.71-182.24] |

| 10000 | multi | proxy | 360.0 [359.0-360.0] | 8.35 [8.35-8.36] | 7.96 [7.95-7.97] | 11.27 [11.21-11.32] | 11.77 [11.77-11.82] | 21.34 [21.09-21.80] | 119.70 [119.62-119.71] | 66.52 [65.72-66.60] | 2.08 [2.02-2.11] | 0.58 [0.55-0.59] | 5.50 [5.50-5.50] | 5.51 [5.51-5.51] |

| 25000 | single | source | 7.0 [7.0-7.0] | 468.59 [466.19-469.15] | 460.24 [459.79-460.52] | 510.16 [504.48-511.58] | 510.16 [504.48-511.58] | 510.16 [504.48-511.58] | 2.13 [2.13-2.15] | 1.96 [1.95-1.98] | 38.34 [34.98-40.31] | 0.48 [0.46-0.51] | 456.49 [455.69-456.62] | 463.45 [457.51-465.08] |

| 25000 | single | proxy | 208.0 [208.0-208.0] | 14.47 [14.47-14.48] | 14.31 [14.30-14.35] | 14.97 [14.96-14.98] | 15.10 [15.04-15.16] | 28.95 [28.68-29.90] | 69.09 [69.06-69.11] | 45.24 [44.42-45.65] | 4.39 [4.39-4.40] | 0.58 [0.58-0.58] | 11.69 [11.69-11.69] | 11.71 [11.71-11.71] |

| 25000 | multi | source | 7.0 [7.0-7.0] | 467.80 [466.22-469.36] | 457.20 [457.01-457.61] | 534.85 [529.89-535.55] | 534.85 [529.89-535.55] | 534.85 [529.89-535.55] | 2.14 [2.13-2.14] | 1.87 [1.87-1.89] | 65.78 [65.52-67.20] | 0.48 [0.47-0.49] | 469.75 [462.62-470.71] | 584.74 [547.44-587.10] |

| 25000 | multi | proxy | 172.0 [172.0-173.0] | 17.45 [17.43-17.56] | 20.61 [20.35-20.70] | 21.96 [21.92-22.16] | 22.78 [22.62-23.98] | 37.45 [37.31-37.92] | 57.31 [56.95-57.36] | 26.70 [26.37-26.80] | 9.66 [9.64-9.82] | 0.48 [0.47-0.49] | 11.66 [11.66-11.66] | 11.69 [11.68-11.69] |

| 50000 | single | source | 5.0 [5.0-5.0] | 768.07 [767.64-768.44] | 752.09 [751.92-752.24] | 833.59 [833.26-833.62] | 833.59 [833.26-833.62] | 833.59 [833.26-833.62] | 1.30 [1.30-1.30] | 1.20 [1.20-1.20] | 69.01 [68.53-69.39] | 20.14 [20.01-20.19] | 795.54 [795.05-795.75] | 993.32 [993.06-993.73] |

| 50000 | single | proxy | 119.0 [116.0-120.0] | 25.41 [25.19-25.90] | 25.31 [25.23-25.31] | 25.60 [25.57-29.94] | 25.89 [25.72-31.20] | 49.88 [40.02-67.63] | 39.35 [38.61-39.69] | 20.05 [14.79-24.99] | 15.00 [13.89-16.61] | 0.48 [0.47-0.51] | 21.79 [21.78-21.79] | 21.82 [21.82-21.83] |

| 50000 | multi | source | 5.0 [5.0-5.0] | 779.98 [779.91-780.05] | 751.11 [750.98-751.58] | 896.41 [895.88-896.93] | 896.41 [895.88-896.93] | 896.41 [895.88-896.93] | 1.28 [1.28-1.28] | 1.12 [1.11-1.12] | 145.66 [145.42-148.70] | 11.95 [7.82-12.60] | 789.10 [787.42-789.32] | 985.89 [977.02-986.26] |

| 50000 | multi | proxy | 21.0 [18.0-21.0] | 146.76 [146.76-169.37] | 144.14 [143.98-172.50] | 158.00 [154.33-208.06] | 175.80 [174.39-208.06] | 175.80 [174.39-208.06] | 6.81 [5.90-6.81] | 5.69 [4.81-5.73] | 142.01 [141.95-163.68] | 0.45 [0.45-0.52] | 21.96 [21.96-21.97] | 22.00 [22.00-22.01] |

### 6.2 Mixed frame timing (Forward+)

| Count | Archetype | Geometry | Samples (median [range]) | Frame mean ms (median [range]) | p50 | p95 | p99 | Max | Avg FPS | 1% low FPS | CPU process ms | CPU render ms | GPU mean ms | GPU p95 ms |

|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|

| 10000 | single | source | 30.0 [30.0-30.0] | 100.40 [100.36-100.48] | 99.75 [99.62-99.84] | 100.26 [100.26-101.01] | 120.26 [120.13-128.60] | 120.26 [120.13-128.60] | 9.96 [9.95-9.96] | 8.32 [7.78-8.32] | 10.93 [10.59-13.86] | 0.85 [0.77-0.95] | 96.84 [96.83-96.87] | 96.98 [96.91-97.00] |

| 10000 | single | proxy | 181.0 [181.0-181.0] | 16.66 [16.66-16.67] | 16.63 [16.61-16.67] | 16.95 [16.92-16.96] | 17.10 [17.05-17.29] | 25.17 [24.36-25.33] | 60.02 [60.00-60.04] | 39.73 [39.48-41.05] | 1.96 [1.93-1.99] | 0.86 [0.85-0.91] | 13.98 [13.98-13.99] | 14.00 [14.00-14.01] |

| 10000 | multi | source | 26.0 [26.0-26.0] | 119.08 [118.87-119.88] | 118.21 [118.18-119.09] | 120.39 [119.68-124.25] | 147.70 [147.20-148.21] | 147.70 [147.20-148.21] | 8.40 [8.34-8.41] | 6.77 [6.75-6.79] | 18.45 [18.17-18.59] | 2.19 [2.09-2.70] | 114.46 [114.18-115.00] | 115.95 [115.89-116.09] |

| 10000 | multi | proxy | 181.0 [181.0-182.0] | 16.58 [16.57-16.59] | 16.51 [16.44-16.52] | 16.90 [16.88-16.92] | 17.18 [17.10-17.28] | 29.19 [29.02-35.52] | 60.33 [60.28-60.33] | 34.25 [28.15-34.46] | 2.89 [2.85-2.92] | 2.17 [2.15-2.24] | 13.78 [13.78-13.78] | 13.79 [13.79-13.80] |

| 25000 | single | source | 11.0 [10.0-11.0] | 298.86 [298.05-300.35] | 294.93 [294.68-295.58] | 337.05 [336.21-337.53] | 337.05 [336.21-337.53] | 337.05 [336.21-337.53] | 3.35 [3.33-3.36] | 2.97 [2.96-2.97] | 33.09 [32.99-33.66] | 1.62 [1.56-1.84] | 291.68 [290.83-292.75] | 296.62 [292.02-306.95] |

| 25000 | single | proxy | 82.0 [82.0-82.0] | 36.68 [36.67-36.70] | 36.44 [36.44-36.45] | 36.70 [36.62-36.75] | 60.48 [60.47-62.66] | 60.48 [60.47-62.66] | 27.26 [27.25-27.27] | 16.54 [15.96-16.54] | 10.40 [10.33-10.43] | 1.57 [1.54-1.59] | 33.55 [33.55-33.55] | 33.58 [33.58-33.59] |

| 25000 | multi | source | 11.0 [11.0-11.0] | 291.13 [273.78-294.76] | 289.57 [288.90-289.61] | 304.97 [304.97-354.38] | 304.97 [304.97-354.38] | 304.97 [304.97-354.38] | 3.43 [3.39-3.65] | 3.28 [2.82-3.28] | 48.76 [48.56-48.89] | 4.79 [4.69-5.00] | 276.42 [259.42-284.76] | 288.05 [284.83-288.18] |

| 25000 | multi | proxy | 82.0 [82.0-82.0] | 36.74 [36.71-36.80] | 36.07 [36.05-36.09] | 36.85 [36.60-36.88] | 86.60 [85.05-90.88] | 86.60 [85.05-90.88] | 27.22 [27.17-27.24] | 11.55 [11.00-11.76] | 15.50 [15.46-15.56] | 5.29 [5.23-5.41] | 33.13 [33.13-33.13] | 33.15 [33.15-33.15] |

| 50000 | single | source | 7.0 [7.0-7.0] | 489.76 [489.57-489.92] | 478.78 [478.64-479.09] | 557.44 [557.28-558.04] | 557.44 [557.28-558.04] | 557.44 [557.28-558.04] | 2.04 [2.04-2.04] | 1.79 [1.79-1.79] | 65.96 [65.56-66.88] | 2.50 [2.45-2.88] | 486.02 [485.81-486.13] | 556.89 [556.50-557.23] |

| 50000 | single | proxy | 43.0 [43.0-43.0] | 69.93 [69.92-70.11] | 68.08 [68.07-68.12] | 68.85 [68.76-68.87] | 144.96 [144.74-146.33] | 144.96 [144.74-146.33] | 14.30 [14.26-14.30] | 6.90 [6.83-6.91] | 39.02 [37.81-39.40] | 2.56 [2.51-2.68] | 64.56 [64.56-64.56] | 64.60 [64.60-64.61] |

| 50000 | multi | source | 7.0 [7.0-7.0] | 493.81 [493.75-494.11] | 477.03 [476.90-477.29] | 596.89 [594.97-599.92] | 596.89 [594.97-599.92] | 596.89 [594.97-599.92] | 2.03 [2.02-2.03] | 1.68 [1.67-1.68] | 101.22 [100.40-102.31] | 9.77 [9.76-10.25] | 488.91 [481.92-488.99] | 601.29 [552.57-601.43] |

| 50000 | multi | proxy | 37.0 [20.0-37.0] | 83.01 [82.10-156.34] | 70.08 [68.79-155.78] | 117.94 [117.12-243.77] | 188.97 [187.95-243.77] | 188.97 [187.95-243.77] | 12.05 [6.40-12.18] | 5.29 [4.10-5.32] | 66.93 [65.85-135.87] | 9.93 [9.67-12.97] | 63.96 [63.95-63.98] | 64.01 [63.99-64.03] |

**Reading the results:**
- **Frozen far (dominant GPU geometry workload):** mean frame time drops from 155.00 to 8.09 ms (94.8%), 184.57 to 8.35 ms (95.5%), 468.59 to 14.47 ms (96.9%), 467.80 to 17.45 ms (96.3%), 768.07 to 25.41 ms (96.7%), and 779.98 to 146.76 ms (81.2%) across the 10k single/multi, 25k single/multi and 50k single/multi cells. Avg FPS rises 6.45 -> 123.60 (10k single), 5.42 -> 119.70 (10k multi), 1.30 -> 39.35 (50k single); 1% low rises 5.70 -> 85.48 (10k single) and 1.20 -> 20.05 (50k single). GPU mean falls 150.61 -> 5.55 ms (10k single), 176.33 -> 5.50 ms (10k multi), 795.54 -> 21.79 ms (50k single), and 789.10 -> 21.96 ms (50k multi).
- **Mixed:** active nodes retain full source geometry, so improvement is bounded by the active portion: mean frame time drops 100.40 -> 16.66 ms (10k single), 119.08 -> 16.58 ms (10k multi), 298.86 -> 36.68 ms (25k single), 291.13 -> 36.74 ms (25k multi), 489.76 -> 69.93 ms (50k single), 493.81 -> 83.01 ms (50k multi). GPU mean falls 486.02 -> 64.56 ms at 50k single mixed (source > proxy geometry still includes 3,523 active source entities).
- **50k multi bottleneck shift:** proxy far geometry drops GPU mean from 789.10 to 21.96 ms, but CPU process time stays ~142 ms (145.66 source -> 142.01 proxy) because two MultiMesh layers at 50k entities accumulate up to 4 fixed 30 Hz simulation ticks per slow frame in the benchmark driver; frame mean is 146.76 ms (source 779.98). This is CPU far update/upload work, not GPU geometry. The 50k single proxy cell has one layer and a much lower 25.41 ms mean (CPU process 15.00 ms). This is the direct Phase 2B-3 bottleneck.
- **Active-only / frozen_no_far invariants:** the following two scenarios render identical geometry/counts in source and proxy modes; comparisons are included to show configuration does not change active behavior and to expose measurement noise. The 25k active-only sequential source cells were externally throttled (~446/441 ms vs later proxy ~372/369 ms); an alternating recheck (single: source median 372.26 ms vs proxy 372.16 ms; multi: source 378.56 vs proxy 401.32 with overlapping 369-419 vs 369-423 ranges) confirms shared host drift rather than a proxy effect. Frozen-no-far stays ~3.8 ms in every cell (no geometry). Active-only primitives and rendered instances match exactly between source/proxy.

### 6.3 Resource counts, memory, registration/setup (Forward+)

| Count | Archetype | Geometry | Active | Far visual | Rendered inst | Visible MM layers | Visible MM inst | Draw calls | Primitives | Expected prim | Static d MiB | Video d MiB | Reg ms | Setup ms |

|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|

| 10000 | single | source | 0 | 10,000 | 10,000 | 1 | 10,000 | 1 | 42,240,000 | 42,240,000 | 7.5 | 32.3 | 0.54 | 151.9 |

| 10000 | single | proxy | 0 | 10,000 | 10,000 | 1 | 10,000 | 1 | 800,000 | 800,000 | 7.8 | 27.0 | 0.61 | 184.9 |

| 10000 | multi | source | 0 | 10,000 | 20,000 | 2 | 20,000 | 3 | 42,280,000 | 42,280,000 | 10.6 | 39.0 | 0.77 | 117.3 |

| 10000 | multi | proxy | 0 | 10,000 | 20,000 | 2 | 20,000 | 3 | 820,000 | 820,000 | 10.7 | 28.5 | 2.44 | 121.3 |

| 25000 | single | source | 0 | 25,000 | 25,000 | 1 | 25,000 | 1 | 105,600,000 | 105,600,000 | 10.5 | 39.0 | 0.67 | 265.4 |

| 25000 | single | proxy | 0 | 25,000 | 25,000 | 1 | 25,000 | 1 | 2,000,000 | 2,000,000 | 10.7 | 28.5 | 0.67 | 261.7 |

| 25000 | multi | source | 0 | 25,000 | 50,000 | 2 | 50,000 | 3 | 105,700,000 | 105,700,000 | 16.6 | 52.5 | 0.81 | 176.9 |

| 25000 | multi | proxy | 0 | 25,000 | 50,000 | 2 | 50,000 | 3 | 2,050,000 | 2,050,000 | 16.6 | 34.5 | 2.59 | 190.3 |

| 50000 | single | source | 0 | 50,000 | 50,000 | 1 | 50,000 | 1 | 211,200,000 | 211,200,000 | 16.5 | 52.5 | 0.54 | 310.5 |

| 50000 | single | proxy | 0 | 50,000 | 50,000 | 1 | 50,000 | 1 | 4,000,000 | 4,000,000 | 16.7 | 34.5 | 0.61 | 348.3 |

| 50000 | multi | source | 0 | 50,000 | 100,000 | 2 | 100,000 | 3 | 211,400,000 | 211,400,000 | 28.6 | 79.5 | 0.76 | 293.0 |

| 50000 | multi | proxy | 0 | 50,000 | 100,000 | 2 | 100,000 | 3 | 4,100,000 | 4,100,000 | 28.6 | 79.5 | 2.39 | 316.5 |

| Count | Archetype | Geometry | Active | Far visual | Rendered inst | Visible MM layers | Visible MM inst | Draw calls | Primitives | Expected prim | Static d MiB | Video d MiB | Reg ms | Setup ms |

|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|

| 10000 | single | source | 692 | 5,716 | 6,408 | 1 | 5,716 | 4 | 27,067,392 | 27,067,392 | 9.9 | 28.4 | 0.78 | 212.5 |

| 10000 | single | proxy | 692 | 5,716 | 6,408 | 1 | 5,716 | 3 | 3,380,288 | 3,380,288 | 10.1 | 26.4 | 0.61 | 228.9 |

| 10000 | multi | source | 692 | 5,716 | 12,816 | 2 | 11,432 | 12 | 27,093,024 | 27,093,024 | 19.5 | 32.3 | 0.76 | 213.8 |

| 10000 | multi | proxy | 692 | 5,716 | 12,816 | 2 | 11,432 | 9 | 3,394,488 | 3,394,488 | 19.6 | 27.8 | 2.67 | 221.6 |

| 25000 | single | source | 1,790 | 14,238 | 16,028 | 1 | 14,238 | 4 | 67,702,272 | 67,702,272 | 17.2 | 32.3 | 0.54 | 331.2 |

| 25000 | single | proxy | 1,790 | 14,238 | 16,028 | 1 | 14,238 | 3 | 8,700,000 | 8,700,000 | 17.3 | 28.5 | 0.61 | 367.5 |

| 25000 | multi | source | 1,790 | 14,238 | 32,056 | 2 | 28,476 | 12 | 67,766,384 | 67,766,384 | 43.7 | 40.4 | 0.82 | 492.7 |

| 25000 | multi | proxy | 1,790 | 14,238 | 32,056 | 2 | 28,476 | 9 | 8,735,636 | 8,735,636 | 43.8 | 34.4 | 2.75 | 504.1 |

| 50000 | single | source | 3,523 | 28,308 | 31,831 | 1 | 28,308 | 4 | 134,454,144 | 134,454,144 | 29.5 | 39.0 | 0.53 | 543.0 |

| 50000 | single | proxy | 3,523 | 28,308 | 31,831 | 1 | 28,308 | 3 | 17,145,792 | 17,145,792 | 29.7 | 36.0 | 0.64 | 605.1 |

| 50000 | multi | source | 3,523 | 28,308 | 63,662 | 2 | 56,616 | 12 | 134,581,468 | 134,581,468 | 82.4 | 56.7 | 0.73 | 853.2 |

| 50000 | multi | proxy | 3,523 | 28,308 | 63,662 | 2 | 56,616 | 9 | 17,216,500 | 17,216,500 | 82.4 | 56.7 | 2.41 | 868.6 |

*Registration cost (aggregate across all 36 Forward+ runs per archetype/geometry):* single source median 0.54 ms (range 0.32-0.96) vs proxy 0.61 ms (0.36-0.82); multi source 0.74 ms (0.45-0.96) vs proxy 2.44 ms (1.47-5.17). The multi proxy adds a one-time validation and two-surface proxy material bake/duplicate at registration; it stays ~2 ms and is independent of entity count. `setup_total_ms` in the tables includes world/scene creation, registration, spawning all entities and the first setup tick; proxy vs source remains in the same order of magnitude (for example 50k frozen-far single 310.5 -> 348.3 ms, multi 293.0 -> 316.5 ms; 50k mixed single 543.0 -> 605.1 ms, multi 853.2 -> 868.6 ms). Setup medians/ranges are noisy because they include one-time host spawn/tick variance; per-trial values are retained in `summary.json`.
- **Memory:** static memory delta is essentially unchanged (proxy +0.0 to +0.2 MiB in typical cells, reflecting small authored proxy resources/copies); video memory delta was lower in several rendered-proxy cells (for example 10k frozen-far single 32.3 -> 27.0 MiB, multi 39.0 -> 28.5 MiB; 25k single 39.0 -> 28.5, multi 52.5 -> 34.5; 50k single 52.5 -> 34.5), while 50k multi frozen-far and some mixed cells were unchanged (79.5 and 56.7 MiB respectively). These are engine `RENDER_VIDEO_MEM_USED`/`MEMORY_STATIC` deltas, not process RSS; do not treat every cell as a guaranteed VRAM reduction.
- **Draw calls/instances/layers:** validated rendered instances and visible MultiMesh layers are identical between source/proxy for every scenario/cell (e.g. multi 10k frozen-far: 2 layers, 20,000 visible MM instances, 20,000 rendered instances). Forward+ raw draw calls decrease in some mixed cells (single 4 -> 3; multi 12 -> 9 at each count) and stay 1/3 for one-layer/two-layer frozen-far; draw counts are backend counters and do not represent layer count. All primitive counts equal exact expected active+proxy geometry as listed above.

### 6.4 Mobile and Compatibility 10k cross-check

Two independent trials per cell; source and proxy both use the same 10k scenes. Compatibility viewport GPU timing is unavailable (reported as `-`, JSON null). Raw draw counters are backend-specific (Mobile: 693/1386 in mixed for single/multi; Compatibility: 693/2079; Forward+ batches differently) while primitive counts and rendered geometry checks are exact on all backends.

| Backend | Archetype | Scenario | Samples S -> P | Frame mean ms S -> P | Mean reduction | Avg FPS S -> P | 1% low FPS S -> P | GPU mean ms S -> P |

|---|---|---|---:|---:|---:|---:|---:|---:|

| mobile | single | frozen_far | 25 [25-25] -> 490 [485-495] | 123.29 [122.98-123.60] -> 6.12 [6.06-6.19] | 95.0% | 8.11 -> 163.32 | 6.96 -> 91.25 | 118.93 -> 3.58 |

| mobile | multi | frozen_far | 25 [25-25] -> 444 [443-444] | 123.91 [123.61-124.20] -> 6.78 [6.77-6.78] | 94.5% | 8.07 -> 147.55 | 6.07 -> 61.88 | 117.86 -> 3.71 |

| mobile | single | mixed | 38 [38-38] -> 237 [236-238] | 79.35 [79.34-79.37] -> 12.69 [12.62-12.77] | 84.0% | 12.60 -> 78.79 | 9.75 -> 40.15 | 76.08 -> 10.11 |

| mobile | multi | mixed | 38 [38-38] -> 234 [233-235] | 80.43 [80.39-80.47] -> 12.88 [12.83-12.93] | 84.0% | 12.43 -> 77.66 | 8.36 -> 42.62 | 76.23 -> 10.22 |

| gl_compatibility | single | frozen_far | 16 [16-16] -> 418 [413-422] | 189.61 [189.44-189.77] -> 7.19 [7.11-7.28] | 96.2% | 5.27 -> 139.02 | 5.24 -> 65.92 | unavailable |

| gl_compatibility | multi | frozen_far | 17 [17-17] -> 370 [362-377] | 183.81 [182.91-184.72] -> 8.14 [7.96-8.32] | 95.6% | 5.44 -> 122.93 | 4.83 -> 54.73 | unavailable |

| gl_compatibility | single | mixed | 27 [27-27] -> 183 [182-184] | 114.22 [114.22-114.23] -> 16.41 [16.33-16.50] | 85.6% | 8.75 -> 60.93 | 8.72 -> 39.96 | unavailable |

| gl_compatibility | multi | mixed | 30 [30-30] -> 91 [76-106] | 101.87 [101.68-102.07] -> 34.08 [28.33-39.84] | 66.5% | 9.82 -> 30.20 | 8.63 -> 21.90 | unavailable |

Active-only and frozen-no-far cross-checks showed identical primitives/instances (for example Mobile active-only 42.24M single / 42.28M multi primitives both source/proxy; frozen-no-far 0 primitives), with expected two-trial host variance (e.g. Compatibility active-only multi 351.78 vs 326.22 ms, same 42.28M primitives).

### 6.5 Trial variability and sample limits

- Sample counts are intentionally reported with ranges in the tables: slow source cells have only 5-7 samples/trial at 25k-50k (so p95/p99/max are close or equal and are sample-limited; do not overclaim tail accuracy), while proxy 10k frozen-far has 359-372 samples and proxy 10k mixed ~181 samples. Proxy 50k single frozen-far has 116-120 samples; 50k multi proxy has 18-21 samples (because CPU updates slow it down). Full per-trial p50/p95/p99/max/ranges are in `summary.json`.
- Frame-time distributions can be bimodal on this driver (for example 25k multi proxy frozen-far has mean 17.45 ms while p50 is 20.62 ms with a 12.5 ms minimum); reporting mean, p50, p95, p99 and max together avoids hiding pacing structure.
- 100k was not measured in Phase 2B-2: Phase 2A recorded Forward+ Vulkan TDR/device loss on source 100k frozen-far cells and a 240 s timeout on one 100k multi active-only run; forcing 100k again would violate the "only if stable without forcing TDR/timeouts" rule. Proxy 100k remains a candidate for a future bounded run after Phase 2B-3 CPU/upload work.

## 7. Limitations and remaining bottlenecks

- **Not automatic proxy authoring:** proxies are authored assets in source mesh local space. This pass uses low-poly sphere/triangle fixtures to measure geometry savings; no decimator/import pipeline, texture/LOD fidelity metric, or comparison against full-detail source pixels was added. Windowed proxy parity compares far rendering against an active reference built from the same proxy meshes and source-resolved materials, not against full-detail source silhouettes.
- **Active geometry unchanged:** active-only and the active portion of mixed still render full source meshes and remain GPU-bound at high counts (10k active-only ~150 ms; 50k active-only ~735-740 ms on this GPU). Proxy geometry only addresses the frozen far band.
- **CPU far update/upload at scale:** 50k multi proxy frozen-far spends ~142 ms/frame in CPU process/update (2 layers x 50k instances x catch-up ticks) despite GPU time falling to ~22 ms. MultiMesh buffer generation/upload and layer count per entity are now the dominant far-band cost. Phase 2B-3 should target this (e.g. upload/delta optimization or spatial chunking/indexing) before expanding entity counts.
- **Environment and sample scope:** one old laptop GPU/CPU, Windows 10, Godot 4.7.2; 3 Forward+ trials and 2 cross-backend trials; host/GPU throttling was observed on the 25k active-only sequential pair and addressed with an alternating recheck. Compatibility has no GPU timer. Video/static memory are engine counters, not process RSS. 100k and other hardware remain untested.
- **Legacy parity harness:** `far_visual_parity.gd` was intentionally left unchanged; it assumes RGBA8 and passes its documented OpenGL invocation, while Vulkan/Mobile source parity is verified by `rendered_benchmark.gd --verify-only` (which normalizes the viewport image format).

## 8. Raw evidence and reproducibility

Evidence root: `docs/evidence/2026-12-19-far-visual-proxies/`

- `summary.json` - all 80 cells, per-trial values, medians and ranges for frame/CPU/GPU/count/memory/registration metrics.
- `summary.md` - full human-readable tables for Forward+, Mobile and Compatibility.
- `forward_plus_source/`, `forward_plus_proxy/` - 72 runs each (`raw-output.txt`, `runs.jsonl`, `run-set.json`, `verify-output.txt`); implementation benchmark commit recorded as `5d34d0cf4262c306b0bd20258d9556b25724711d`, clean tracked worktree at start.
- `mobile_10k_source/`, `mobile_10k_proxy/`, `gl_compatibility_10k_source/`, `gl_compatibility_10k_proxy/` - 16 runs per directory, same schema.
- `active_only_25k_recheck/` - alternating source/proxy recheck logs and `recheck-summary.txt`.
- `verification/` - 15 logs plus `verification-summary.txt` (headless 4.6/4.7.2/4.8 and cpp/hybrid, determinism cpp/hybrid, source parity on 3 renderers, proxy parity on 3 renderers + Godot 4.6/4.8, legacy GL parity).

Primary runner command shape (Forward+ source/proxy; same flags with backend/geometry changed for cross-checks):

```powershell
python tools/run_rendered_benchmark.py --godot <Godot_4.7.2_console.exe> --backend forward_plus `
  --far-geometry proxy --counts 10000,25000,50000 --archetypes single,multi `
  --scenarios active_only,frozen_no_far,frozen_far,mixed --trials 3 `
  --warmup 1.5 --duration 3.0 --min-samples 5 --max-duration 15.0 --timeout 240 `
  --out-dir <evidence>/forward_plus_proxy --benchmark-commit 5d34d0cf4262c306b0bd20258d9556b25724711d
python tools/summarize_rendered_benchmark.py <evidence>/forward_plus_source <evidence>/forward_plus_proxy ... `
  --json-out <evidence>/summary.json --md-out <evidence>/summary.md
```

## 9. CI status

- Implementation commits **`67fdc55`** and **`5d34d0c`** were pushed to `main`.
- GitHub Actions run **[`50449613093`](https://github.com/sadi21863-bit/BubbleLOD/actions/runs/50449613093)** on implementation commit `5d34d0cf4262c306b0bd20258d9556b25724711d` completed with **conclusion `success`**, **14/14 jobs green**:
  - 9 build legs: Linux/Windows/macOS/Android/Web `cpp` (including Web release double), Linux/Windows `hybrid`, Windows MSVC (`build-msvc`), and the CMake 3.17.5 alternative build (`build-cmake`);
  - 4 smoke legs: Ubuntu/Windows Godot 4.7.2 on the `cpp` artifacts, Godot 4.6-stable `smoke-test-46`, Godot 4.8-stable `smoke-test-48`;
  - 1 determinism leg comparing Linux cpp and hybrid hashes.
- Documentation/evidence changes for this report are a follow-up docs-only commit after the measured code commit; no further implementation changes are included.

## 10. Recommended next step (stop point)

Phase 2B-3 should focus on **far-band CPU update/upload cost and spatial chunking/indexing** (especially multi-layer 50k+ populations), while preserving the Phase 2B-1 API/validation/material contracts and keeping source/parity verification unchanged. No Phase 2B-3 code or upload optimization is included in this deliverable.
