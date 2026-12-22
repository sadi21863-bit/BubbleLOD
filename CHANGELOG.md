# Changelog

All notable changes to BubbleLOD are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.0] - 2026-12-22

Phase 2B-3 feature release: optional authored far-visual proxies, clean-tick
far-band fast path with incremental dirty updates, detailed far-band stage
profiling, and pooled-node lifecycle/payload hardening. No new public method,
property, or signal was added; `get_stage_profile()` gains 24 additive keys
(37 total), and save format version 2 remains readable from version 1
snapshots.

### Added

- Phase 2B-3 far-band clean-frame fast path and membership-stable incremental dirty updates: unchanged ticks skip far scans, transforms/bounds/population, `MultiMesh.set_buffer()`, AABB updates and visibility calls after layer-node validation; moving far members are rewritten in place with conservative expand-only bounds and exact full rebuilds after 600 dirty updates or 2x diagonal growth; structural changes and defensive preflight mismatches invalidate and fall back to the full rebuild path. T28 adds 39 checks (suite now 249).
- Detailed Phase 2B-3 far-band profiling: `get_stage_profile()` keeps its 13 original keys and adds 24 additive keys (12 detailed timing fields and 12 counters), for 37 total. Profiling remains disabled by default and the normal production loops are unchanged when disabled.
- Continuous-focus far-band benchmark scenario (`demo/test/benchmark_continuous_focus.gd`) and summarizer (`tools/summarize_continuous_focus.py`), with debug, release-configured and rendered evidence in `docs/far-band-dirty-tracking-2026-12-19.md` and `docs/evidence/2026-12-19-far-band-review/`.
- Optional authored far-visual proxy meshes: `register_archetype()` accepts a fourth `far_proxies: Dictionary = {}` mapping strict relative source `NodePath` keys (`.` for a root mesh) to non-null `Mesh` resources. Active nodes always use the original scene; mapped far layers use proxies with source-authoritative per-surface materials (including null clearing on a private copy) and preserved `material_overlay`, unmapped layers fall back to source, and registration validates paths/targets/surface counts/proxy AABBs atomically. Normalized proxy configuration participates in idempotent re-registration and rejection; save format remains version 2. Headless T27 adds 38 checks (suite now 205) and a separate windowed `far_proxy_parity.gd` verifies proxies on Forward+, Mobile and Compatibility.
- Rendered benchmark `--far-geometry=source|proxy` supports source-vs-proxy comparisons with general surface primitive-type/element accounting, per-layer proxy mesh/surface/primitive verification and registration/setup cost fields. The Phase 2B report and raw Forward+ 10k/25k/50k plus Mobile/Compatibility 10k evidence are in `docs/far-visual-proxies-2026-12-19.md` and `docs/evidence/2026-12-19-far-visual-proxies/`.
- Optional pooled-node lifecycle hooks on the archetype root script:
  `_bubble_lod_capture_state(handle)`, `_bubble_lod_reset_state()` and
  `_bubble_lod_restore_state(payload, handle)`, so game-owned state survives
  pool reuse and save/load. Activation now resets the root transform (to the
  archetype baseline plus slot position/yaw), visibility and process mode.
- `set_entity_payload(handle, payload)` / `get_entity_payload(handle)`:
  opaque, sparse, per-entity payloads keyed by generational handle. Payloads
  must be data-only Variants (no Objects, Callables, Signals, RIDs, or cyclic
  containers); non-data values are rejected.
- Save format version 2 adds an optional per-slot payload section. Version 1
  snapshots remain readable with no payloads.
- Optional stage-level profiling: `set_profiling_enabled()`,
  `is_profiling_enabled()` and `get_stage_profile()` report the latest tick's
  integration, activation scan/sort, node acquisition/activation,
  deactivation, far collection, transform/bounds generation and MultiMesh
  upload timings plus far layer/entity counts. Disabled by default with only
  boolean flag checks on normal ticks.
- `benchmark.gd` now reports p99/max/mean and engine/CPU metadata, supports
  `--archetype=multi` and `--profile`, and `benchmark_registration.gd` measures
  registration cost with far visuals on/off. The 2026-12-18 multi-count CPU
  baseline and profiler report is in `docs/benchmark-baseline-2026-12-18.md`.
- Headless suite coverage T20-T26 (including T21b) for hook order, baseline
  reset, payload validation and round-trips, version 1 compatibility, hook
  re-entrancy refusal, archetype re-registration, far-visual layers, baked
  surface materials, mesh-extent bounds, external deletion of helper nodes,
  non-uniform-baseline yaw preservation, stage profiling, and the
  `far_visual_parity.gd` windowed active-vs-far pixel comparison.
- CI checks the CMake alternative with CMake 3.17.5 and compares the
  `cpp`-profile and `hybrid`-profile determinism hashes.
- Windowed rendered benchmark (`demo/test/rendered_benchmark.gd`) plus
  reproducible runner/summarizer tools (`tools/run_rendered_benchmark.py`,
  `tools/summarize_rendered_benchmark.py`) for active-only, invisible frozen,
  far-visual-only and mixed single-/multi-mesh scenarios: frame-time
  distribution, 1% low FPS, CPU simulation + render submission time, GPU
  viewport time where exposed, raw draw calls, validated rendered instances,
  MultiMesh layers/instances, memory and tier counts, with built-in
  pixel/transform/transition verification and hidden/invalid-instance checks.
  The 2026-12-18 Forward+ matrix, Mobile/Compatibility cross-checks and raw
  evidence are in `docs/rendered-benchmark-2026-12-18.md` and
  `docs/evidence/2026-12-18-rendered-benchmark/`.

### Changed

- `get_stage_profile()` is now a 37-key additive script-visible data/API surface (13 original + 24 new keys); callers that enumerate every Dictionary key will see the additions. No new public method, property, or signal was added.
- Far-band non-finite handling is consistent through the shared `far_band_contains()` predicate: non-finite positions or yaw are excluded from far membership, non-finite focus is treated as unresolvable, active entities with non-finite positions deactivate, and non-finite velocity remains bounded moving-slot bookkeeping rather than causing rebuild loops.
- External far-layer mutation recovery is limited to supported invalidation: layer-node deletion/queue-free and direct local visibility toggles are recovered, while reparenting or detaching live layer nodes, ancestor hiding, and arbitrary MultiMesh/mesh/material replacement are unsupported and are not automatically repaired. No public resync API was added.
- Worst-case continuous-focus workloads that move focus every tick still take the full-rebuild path: measured slowdowns were up to +17.45% in debug and up to +7.91% in release-configured runs on the single tested host (the 10k multi release difference was inconclusive because trial means overlapped); clean-frame savings are not a general hardware guarantee. See `docs/performance.md` and `docs/far-band-dirty-tracking-2026-12-19.md` for full qualifications.
- Re-registering an existing archetype name now also compares normalized far-proxy configuration: same scene + same resolved proxy mapping remains an idempotent no-op, while a different/missing proxy configuration is rejected with an error and leaves runtime state untouched.
- The rendered benchmark derives expected primitive counts from mesh surface primitive types and array/index element counts instead of assuming triangles, and verifies proxy layers actually render their configured proxy meshes.
- `register_archetype()` no longer replaces or appends to an existing
  archetype. Re-registering the exact same `PackedScene` resource is an
  idempotent no-op (its `pool_size` is ignored); passing a different scene
  under an existing name logs an error and leaves the pool, active nodes,
  payloads and far visuals untouched.
- Registration captures the archetype baseline (root transform and yaw,
  visibility, process mode, and far-visual layers: relative transforms,
  meshes/material rules and mesh AABBs) from a fresh probe instance before
  committing the name.
- The far-visual band now creates one `MultiMeshInstance3D` per visible static
  `MeshInstance3D` in the archetype scene (instead of using only the first mesh
  and its local scale). Each layer bakes the accumulated relative transform
  and per-surface materials; matching mesh materials reuse the source mesh, a
  shared material uses `material_override`, and differing per-surface overrides
  bake a private mesh copy. Hidden meshes are skipped; skinned meshes and
  blend shapes log a warning because static geometry is used.
- While a state hook is executing, mutating manager APIs are refused with an
  error log: `register_archetype()`, `spawn()`, `despawn()`,
  `set_entity_velocity()`, `set_entity_payload()`, `debug_force_tick()`, and
  `save_world()`/`load_world()` (which return `ERR_BUSY`).

### Fixed

- Far-band runtime tracking now recovers visibility and membership after `load_world()` and `clear_world()` resets: visible far layers are hidden, stale visibility is reconciled on clean ticks and no-focus frames, and loaded velocity/moving tracking is rebuilt without clean-tick churn.
- Deferred retirement preserves post-integration velocity changes and moving-list compaction/reuse updates inverse indices safely, so each moved entity is consumed exactly once and repeated clean ticks remain zero-work.
- Incremental dirty preflight validation runs before any buffer, bounds, or counter mutation and falls back to a full rebuild in the same `update_far_visuals()` call on defensive invariant mismatches, preventing partial writes or duplicate uploads.
- Pooled nodes can no longer leak the previous entity's pitch/roll/scale,
  visibility, process mode, or game-owned state: nodes reset to the archetype
  baseline before reuse, and optional state hooks carry per-entity data.
- `save_world()` captures active-node transforms and hook payloads before
  serializing. `load_world()` validates payload records (distinct live slots,
  non-null data-only values) before commit, and both return `ERR_BUSY` when
  called from a state hook.
- Far-visual transforms preserve nested mesh offsets/rotations, root baseline
  rotation/scale, and multi-mesh scenes. Per-layer bounds are derived from the
  transformed mesh AABBs instead of a fixed 2 m margin around root positions,
  so large or offset meshes are not culled incorrectly.
- An untouched active root preserves its slot yaw even when the archetype
  baseline has non-uniform scale and pitch/roll; gameplay-changed root bases
  still read back their global yaw from the node.
- `PoolRoot` and far-layer `MultiMeshInstance3D` nodes are tracked by
  `ObjectID` rather than cached raw pointers, so external deletion of either
  helper node recreates it on demand instead of dereferencing freed memory.
- The CMake alternative sets `GODOTCPP_API_VERSION` to 4.3 (matching SConstruct)
  so godot-cpp's CMake generator configures successfully, and no longer
  requires CMake 3.19's `COMMAND_ERROR_IS_FATAL`; the declared minimum remains
  3.17.
- Packaging validates shipped inline Markdown links and image references
  (including images nested inside link labels) before writing the zip, rejects
  stale target zips by removing them before validation, and promotes a
  temporary zip only after successful compression.

## [0.1.1] — 2026-12-09

Packaging and documentation release. No API or behaviour changes.

### Fixed

- The packaged README no longer links to screenshots, build scripts or internal
  docs that are absent from the addon zip; the zip now ships `docs/install.md`
  and `docs/performance.md`.
- The zip README is cut at an explicit marker in the repository README, so
  build and CI sections cannot leak into user-facing files.
- Bug-report template now asks for the BubbleLOD version, platform, install
  method and a reproduction; a feature-request template was added.

### Added

- `CONTRIBUTING.md`, `SECURITY.md`, a pull-request template and repository
  Discussions links.
- `docs/install.md`, `docs/performance.md` and a `docs/README.md` index.
- README sections for the problem, plain-language overview, supported
  platforms, Godot versions, performance table, limitations and license.

## [0.1.0] — 2026-12-09

First public build.

### Added

- `BubbleLODManager` GDExtension node: structure-of-arrays entity store,
  fixed-rate frozen tick, proximity bubble with hysteresis, per-tick spawn
  budget, per-archetype pools, optional global `pool_max_size`, and the
  `entity_activated`, `entity_deactivated`, `pool_exhausted` and `focus_lost`
  signals.
- External-deletion watchdog, SceneTree-pause and `time_scale == 0` gating.
- Versioned binary save/load with magic, size and FNV-1a checksum validation,
  atomic writes, and corruption rejection.
- Optional per-archetype far-visual band built on one `MultiMeshInstance3D`
  per archetype, uploaded with a single `set_buffer()` per tick.
- Debug/introspection API: `get_state()`, `query_radius()`, `debug_stats()`.
- Optional Rust tick core behind `simulation_profile=hybrid`, verified
  bit-identical to the C++ path by a hash-based determinism test.
- Demo scene (10k wanderers plus a debug overlay), headless T1–T19 suite,
  100k benchmark, screenshot capture helper, and publisher documentation.

### Packaging

- Asset Store zip with debug (editor) and release (export) libraries for
  Windows x86_64, Linux x86_64, macOS universal, Android arm64 and
  single-threaded Web (wasm32).
- The packaged manifest lists only libraries present in the zip.

[Unreleased]: https://github.com/sadi21863-bit/BubbleLOD/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/sadi21863-bit/BubbleLOD/releases/tag/v0.2.0
[0.1.0]: https://github.com/sadi21863-bit/BubbleLOD/releases/tag/v0.1.0
[0.1.1]: https://github.com/sadi21863-bit/BubbleLOD/releases/tag/v0.1.1
