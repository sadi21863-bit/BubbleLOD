BubbleLOD v0.2.0 is the Phase 2B-3 feature release. It adds optional authored
far-visual proxy meshes, a clean-tick far-band fast path with incremental dirty
updates, detailed far-band stage profiling, and pooled-node lifecycle/payload
hardening. Save format version 2 adds optional per-entity payloads while
remaining readable for version 1 snapshots.

## Compatibility and migration

- **Godot:** 4.6 minimum; tested on **4.7.2-stable**; CI compatibility smoke legs cover **4.6-stable** and **4.8-stable**.
- **Platforms in the zip:** Windows x86_64, Linux x86_64, macOS universal (x86_64 + arm64), Android arm64, and single-threaded Web (wasm32). The zip carries `template_debug` (editor) and `template_release` (export) libraries for all five.
- **Save format:** version 2 (magic, version, size and FNV-1a checksum validation). Version 1 snapshots remain readable without payloads; unknown magic or versions are rejected.
- **API surface:** no new public method, property or signal was added. `get_stage_profile()` keeps its original 13 keys and adds 24 Phase 2B-3 keys (37 total); callers that enumerate every Dictionary key will see the additive surface.
- **Profiles:** the shipped libraries are the default `cpp` profile. The optional Rust core (`simulation_profile=hybrid`) remains a source build for native Linux and Windows; no hybrid binaries are included in the zip.

## Install

1. Download `bubble_lod-addon.zip` and `SHA256SUMS.txt` from the release assets; check the SHA-256.
2. Unzip it and copy `addons/bubble_lod` into your Godot project next to `project.godot`.
3. Reload the project; `BubbleLODManager` appears in **Create New Node**.
4. See `docs/install.md` and `docs/quickstart.md` in the package for setup and API details.

## Changes

### Added

- Optional authored far-visual proxy meshes via the fourth `register_archetype()` argument `far_proxies: Dictionary` (relative source `NodePath` -> non-null `Mesh`). Active nodes keep the original scene, mapped far layers render proxies with source-authoritative per-surface materials (including null clearing) and `material_overlay`, and unmapped layers fall back to the source mesh. Registration validates proxy paths, targets, surface counts and AABBs atomically.
- Far-band clean-frame fast path and membership-stable incremental dirty updates. Unchanged far ticks skip far scans, transforms, uploads and AABB/visibility work; moving far members are rewritten in place with conservative expand-only bounds and exact full rebuilds after 600 dirty updates or 2x diagonal growth. Structural changes and defensive preflight mismatches invalidate and fall back to the full rebuild path.
- Detailed `get_stage_profile()` counters/timings: 24 additive keys (12 timing fields and 12 counters) on top of the original 13.
- Pooled-node lifecycle hooks (`_bubble_lod_capture_state`, `_bubble_lod_reset_state`, `_bubble_lod_restore_state`) and data-only per-entity payloads through `set_entity_payload()` / `get_entity_payload()`. Save format version 2 stores optional payloads; version 1 snapshots remain readable.
- A rendered-benchmark runner/summarizer and a continuous-focus headless benchmark scenario, with evidence reports in the repository (`docs/` and `docs/evidence/`). Headless suite coverage is T1-T28 (249 checks).

### Changed

- Re-registering an existing archetype name is now strict: the exact same `PackedScene` is an idempotent no-op, while a different scene or far-proxy configuration is rejected without changing runtime state.
- Far-band non-finite handling is centralized in the shared finite-check predicate: non-finite positions/yaw are excluded from far membership, non-finite focus is unresolvable and hides far visuals, active entities with non-finite positions deactivate, and non-finite velocity remains bounded moving-slot bookkeeping. NaN inputs are tested; +/-Infinity follows the same finite-check paths but is not separately exercised.
- External far-layer recovery is limited to layer-node deletion/queue-freeing and direct local visibility toggles. Reparenting/detaching live layer nodes, ancestor hiding, and arbitrary MultiMesh/mesh/material replacement are unsupported and not automatically repaired; there is no resync method.
- Worst-case continuous-focus workloads that move focus every tick still take the full-rebuild path. On the single documented test host they measured slower: up to **+17.45% debug** and **+7.91% release**. Clean-tick savings and these slowdowns are single-host results, not general performance guarantees; see [docs/performance.md](https://github.com/sadi21863-bit/BubbleLOD/blob/main/docs/performance.md).
- Packaging now validates shipped inline Markdown links and image references before writing the zip, removes stale target zips before validation, and promotes a temporary zip only after successful compression.

### Fixed

- Far-band runtime tracking recovers visibility and membership after `load_world()` and `clear_world()` resets, including stale visibility reconciliation on clean/no-focus ticks and loaded velocity tracking rebuilt without clean-tick churn.
- Deferred retirement preserves post-integration velocity changes and moving-list compaction/slot reuse updates inverse indices safely, consuming each moved entity exactly once.
- Incremental dirty preflight runs before any buffer, bounds or counter mutation and falls back to a full rebuild in the same call on defensive invariant mismatches.
- Pooled nodes reset to the archetype baseline before reuse (transform/scale/visibility/process mode), and optional hooks/payloads preserve game-owned state across pool reuse and save/load.
- Far-visual transforms preserve nested mesh offsets/rotations, root baseline rotation/scale, multi-mesh scenes, and transformed mesh AABBs; helper `PoolRoot` and layer nodes are tracked by `ObjectID` so external deletion is recovered safely.
- The packaged manifest lists only libraries present in the zip, and shipped docs contain no broken package-relative links.

## Known limitations

- **3D only** (`Node3D`); 2D scenes are not supported.
- Single-threaded, main-thread tick. **No prewarm or fast-travel pass**; activation is limited to the normal per-tick budget.
- Active nodes are authoritative: the manager reads their transforms and never moves them. Frozen entities integrate from their velocity plane only.
- `health` is fixed at 100 and `target` is unused (reserved fields).
- Far visuals are **static meshes**: hidden meshes are skipped; skinned/animated deformation, blend shapes, particles, CSG and other non-mesh visuals are not represented; far instances cast no shadows or GI.
- The optional Rust `hybrid` core is a source build for native Linux/Windows; no hybrid binaries are included in the zip.
- `get_stage_profile()` is an additive 37-key Dictionary surface; profiling is disabled by default.
- Best-case clean-tick far-band improvements and worst-case continuous-focus slowdowns are measured on one Windows laptop host; treat them as relative single-host measurements, not universal guarantees. See [docs/performance.md](https://github.com/sadi21863-bit/BubbleLOD/blob/main/docs/performance.md) for methodology and qualifiers.
- The packaged Markdown validator checks inline relative links/images only (not reference-style links, raw HTML links/images, or heading anchors); see [docs/publishing.md](https://github.com/sadi21863-bit/BubbleLOD/blob/main/docs/publishing.md).

## Verification and scope

A non-publishing release-candidate workflow run ([`51117300946`](https://github.com/sadi21863-bit/BubbleLOD/actions/runs/51117300946), `workflow_dispatch` on `main`, commit [`9a712fd`](https://github.com/sadi21863-bit/BubbleLOD/commit/9a712fd9492d00fc2413548365f546e967198bcb)) built both debug and release libraries for all five platforms and produced a candidate `bubble_lod-addon.zip` (SHA-256 `6b5e1e2f1a35c4f5c7a6726463d0cc3a4116f56abedee22ed8d47fa934b9c993`). The candidate was inspected locally: 19 ZIP entries, 10 manifest library entries with all 10 binaries matching the platform build artifacts, Markdown validation OK (20 local links across 8 Markdown files), and no unwanted build files. Windows x86_64 checks with Godot 4.7.2-stable passed: fresh-install probe, 249/249 checks against the candidate Windows release DLL, and an exported-release headless probe.

The candidate was **not** runtime-tested on Linux, macOS, Android or Web, and the hybrid release profile was not runtime-tested. The human fresh-install ([#1](https://github.com/sadi21863-bit/BubbleLOD/issues/1)), Android/Web exported-project runtime ([#2](https://github.com/sadi21863-bit/BubbleLOD/issues/2)), and macOS real-hardware ([#4](https://github.com/sadi21863-bit/BubbleLOD/issues/4)) verification gates remain open. See [docs/publishing.md](https://github.com/sadi21863-bit/BubbleLOD/blob/main/docs/publishing.md) and the [release-candidate evidence](https://github.com/sadi21863-bit/BubbleLOD/blob/main/docs/evidence/2026-12-22-release-candidate/SUMMARY.md). The tagged release workflow rebuilds and attaches the published zip; check the attached `SHA256SUMS.txt` for the final artifact hash.
