# Asset Store listing - BubbleLOD v0.2.0 release candidate

Internal draft for the v0.2.0 Godot Asset Store submission. The release
candidate package has been verified from a non-publishing workflow run; no
version has been tagged or published yet. Pricing and the AI disclosure are
draft wording; confirm both against the live form.

## Store fields

| Field | Value |
|---|---|
| Name | **BubbleLOD** |
| Summary (≤ 120 chars) | Simulation LOD for large 3D worlds: pooled nodes near the focus, flat arrays beyond, optional MultiMesh horizon. |
| Category | Tools |
| License | MIT — Copyright (c) 2026 BubbleLOD Contributors |
| Source / support | https://github.com/sadi21863-bit/BubbleLOD |
| Issue tracker | https://github.com/sadi21863-bit/BubbleLOD/issues |
| Minimum Godot | 4.6 |
| Maximum Godot | **4.8** |
| Version | **0.2.0** release candidate (latest published release is v0.1.1) |
| Price | Free — the Store's pricing tab is free-only during the beta (optional donations link) |
| Icon | `assets/icon.png` (512×512) |
| Thumbnail | `assets/thumbnail.png` (1280×720, 16:9) |
| Artifact | `bubble_lod-addon.zip` from the eventual tagged `release.yml` run (one zip, five platforms); candidate inspected from non-publishing run `51117300946` |

## Short description

BubbleLOD keeps large Godot 3D populations cheap by splitting them into
simulation tiers. Entities near the focus are backed by pooled `Node3D`s so
normal gameplay works; everything else advances in flat numeric arrays at a
fixed low rate, with an optional MultiMesh band so the horizon stays visible.
No engine rebuild — it is a GDExtension.

## Full description

### Keep 100,000 entities alive without 100,000 nodes

BubbleLOD is a simulation-LOD layer for Godot 4 3D games. It moves a large
population between three tiers as the player moves:

- **Active bubble.** Entities within `activate_radius` (default 150 m) receive
  pooled `Node3D` instances, so animation, physics, scripts and signals work
  normally.
- **Frozen field.** Everything outside exists only in structure-of-arrays float
  planes and advances on a fixed 30 Hz tick, with no nodes. Give entities a
  velocity for cheap drift; `save_world()` persists the whole population.
- **Far-visual band (optional).** Frozen entities between the activate and far
  radius stream into one `MultiMeshInstance3D` per visible static
  `MeshInstance3D` in the archetype scene, preserving accumulated relative
  transforms and surface materials, so distant crowds remain visible without
  per-entity nodes. Optional authored `far_proxies` can replace distant layers
  with lower-detail meshes while active nodes keep the original scene.
- **Fast far band.** Unchanged far-band ticks skip far scans, transforms,
  uploads and AABB/visibility work. Moving far members are updated in place
  through incremental dirty updates, while each affected layer still uploads
  its full packed buffer; structural changes fall back to a full rebuild.

A hysteresis pair (`deactivate_radius` above `activate_radius`) prevents churn
when the player strafes the boundary. Activation is budgeted per tick and
served from per-archetype pools; an optional hard cap plus `pool_exhausted`
keeps memory bounded.

### Features

- Focus-driven swaps between pooled nodes and flat arrays, with configurable
  hysteresis and a per-tick activation budget.
- Per-archetype pools, optional global `pool_max_size`, and pool-exhaustion
  signalling instead of silent allocation.
- Fixed-rate frozen kinematics (`sim_tick_hz`, default 30) with SceneTree-pause
  and `time_scale == 0` gating.
- One MultiMesh far-band layer per visible static `MeshInstance3D` (one for
  the common single-mesh archetype), preserved through full packed-buffer
  `set_buffer()` updates and bounded by transformed mesh extents.
- Authored far-visual proxies via an optional `far_proxies` map, with
  source-authoritative per-surface materials (including null clearing),
  `material_overlay`, proxy bounds validation and source fallback.
- Optional stage profiling: `set_profiling_enabled()` enables or disables
  profiling, and `get_stage_profile()` returns a Dictionary containing the
  original 13 keys plus 24 additive Phase 2B-3 keys (37 total) for detailed
  far-band timings and work counters.
- Versioned binary save/load with magic, version, size and FNV-1a checksum
  validation, atomic writes, and fuzz-tested rejection of corrupt files.
- Signals: `entity_activated`, `entity_deactivated`, `pool_exhausted`,
  `focus_lost`.
- `get_state()`, `query_radius()` and `debug_stats()` for tooling, plus a ready
  demo scene with a debug overlay.
- Optional Rust tick core (`simulation_profile=hybrid`), verified bit-identical
  to the C++ path with a hash-based determinism test.

### Performance

Headless CPU measurements on the development machine (Godot 4.7.2, Windows,
100,000 entities, 512-node pool, 240 forced ticks):

| Mode | Median tick | p95 tick |
|---|---|---|
| Frozen integration only | 0.8 ms | 9.3 ms |
| Full tick, far band off | 4.1 ms | 70.7 ms |
| Full tick, far band on | 12.1 ms | 65.1 ms |

Spawning 100k entities takes roughly 0.15–0.3 s. These are desktop numbers on
an older laptop CPU; budget accordingly on mobile. The bundled 10k demo scene
reports about 0.5–1.5 ms per tick.

**Phase 2B-3 far-band benchmark notes (one documented Windows laptop host):** in
`template_debug` headless measurements at 50,000 frozen far entities, unchanged
far-band tick medians across three trials fell from 10.247 ms to 0.652 ms for
single-mesh (-93.6%) and from 18.846 ms to 0.770 ms for multi-mesh (-95.9%).
Sparse movement rewrites only dirty far members, but each affected layer still
uploads its full packed buffer (`set_buffer` has no partial GPU range update).
Worst-case continuous-focus workloads that invalidate focus every tick remain on
the full-rebuild path and measured slower on that host (+8.56–17.45% debug,
+3.28–7.91% release; the 10k multi release result was inconclusive because trial
means overlapped). These are single-host debug/release measurements, not
universal performance guarantees; see the repository `docs/performance.md` for
methodology and qualifiers.

### Quick start

```gdscript
extends Node3D

@onready var sim: BubbleLODManager = $SimManager

func _ready() -> void:
    sim.player_path = ^"../Player"
    sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256)

    for i in 10_000:
        var pos := Vector3(randf_range(-1000, 1000), 0, randf_range(-1000, 1000))
        var handle := sim.spawn("wanderer", pos, randf() * TAU)
        sim.set_entity_velocity(handle, Vector3(randf_range(-2, 2), 0, randf_range(-2, 2)))
```

The manager ticks itself in `_physics_process()`. See `docs/api.md` for the
full property/method/signal reference and `docs/architecture.md` for the tier
model and save format.

### What is in the zip

```text
addons/bubble_lod/
  bubble_lod.gdextension
  windows/  linux/  macos/  android/  web/
  LICENSE.md  THIRD_PARTY_NOTICES.md  README.md
  docs/api.md  docs/architecture.md  docs/install.md  docs/performance.md
  docs/quickstart.md
```

The packaged README is the user-facing part of the repository README (no build
scripts or internal docs), and every local relative link in the packaged
Markdown is checked during packaging and must resolve inside the zip.

Debug (editor) and release (export) libraries for Windows x86_64, Linux x86_64,
macOS universal, Android arm64 and single-threaded Web (wasm32). Both variants
ship because the stock editor only loads `template_debug`, while exported games
load `template_release`. The manifest is filtered to exactly those platforms, so
every library it advertises is present.

### Requirements and limits

- Godot **4.6+**; tested on **4.6 stable**, **4.7.2 stable** and **4.8 stable**. GDExtension —
  no engine rebuild.
- 3D only (`Node3D`), single-threaded, main-thread tick.
- No prewarm or fast-travel pass; activation is limited to the normal budget.
- Active nodes are authoritative: the manager reads their transforms but never
  moves them. Frozen entities are integrated from their velocity plane.
- Far visuals are static meshes: hidden meshes are skipped, while skinned or
  animated deformation, blend shapes, particles, CSG and other non-mesh visuals
  are not represented, and far instances cast no shadows or GI.
- `health` and `target` are reserved fields (`health` is fixed at 100).
- Save format is version 2; version 1 snapshots remain readable. Files with a
  bad magic or an unsupported version are rejected.
- `get_stage_profile()` is a 37-key additive Dictionary surface (13 original +
  24 Phase 2B-3 keys); no new method, property or signal was added.
- Non-finite focus values hide the far band; non-finite positions/yaw are
  excluded from far membership and active entities with non-finite positions
  deactivate. NaN inputs are tested; ±Infinity shares the finite-check paths
  but is not separately exercised.
- External far-layer node recovery covers deletion/queue-freeing and direct
  local visibility toggles. Reparenting/detaching live layer nodes, ancestor
  hiding, and arbitrary MultiMesh/mesh/material replacement are unsupported
  and not automatically repaired. There is no resync method.
- The shipped libraries are the default `cpp` profile. The optional Rust core
  is a source build (`scons simulation_profile=hybrid`, Rust 1.85+).

### Support

- Source and documentation: https://github.com/sadi21863-bit/BubbleLOD
- Bugs and questions: https://github.com/sadi21863-bit/BubbleLOD/issues
- License: MIT. `THIRD_PARTY_NOTICES.md` covers godot-cpp.

## AI disclosure

**Required field** because parts of the code and docs were AI-assisted. The form
asks whether AI was used; use the wording below (trim it to the form's length
limit if needed):

> Parts of this asset's code and documentation were produced with AI
> assistance. All code is reviewed, built and tested by the publisher; the
> shipped binaries are built from the public source at the tagged commit.

## Changelog - v0.2.0 release candidate

Prepared for v0.2.0; no tag or publication is assigned yet. Curated release
notes are in [`release-notes-v0.2.0.md`](release-notes-v0.2.0.md). Highlights:

- Added optional authored far-visual proxy meshes (`far_proxies`) with strict
  validation, source-authoritative per-surface materials (including null
  clearing), `material_overlay`, proxy bounds and source fallback.
- Added far-band clean-frame fast path and membership-stable incremental dirty
  updates, with conservative bounded bounds (exact full rebuild after 600 dirty
  updates or 2x diagonal growth) and full rebuild fallback for structural
  changes.
- Added pooled-node lifecycle hooks and data-only per-entity payloads; save
  format version 2 remains readable for version 1 snapshots.
- `get_stage_profile()` keeps its original 13 keys and adds 24 additive
  detailed timing/counter keys (37 total); no new method, property or signal.
- Packaging validates shipped inline Markdown links and image references
  (including images nested in link labels), removes stale target zips before
  validation and promotes a temporary zip only after successful compression.
- Documented non-finite input handling and supported/unsupported external
  far-layer mutation behavior.
- Performance qualification: clean frozen-far ticks improved substantially on
  the single tested host, while worst-case continuous-focus workloads remained
  slower in single-host debug/release measurements (see Requirements and
  limits above); no general hardware guarantee is claimed.

Previous released versions: **0.1.1** (packaging/documentation update) and
**0.1.0** (first public build).

## Media checklist

| Asset | Status |
|---|---|
| 16:9 thumbnail, 1280×720 | `assets/thumbnail.png` — present |
| Square icon, 512×512 | `assets/icon.png` — present |
| Screenshots, 16:9 ≥ 1280×720 | `demo/screenshots/demo-01.png` (overview) and `demo-02.png` (bubble rings) — present; recapture with `demo/test/capture.gd` after changing the demo |
| Trailer / GIF | `demo/screenshots/demo.gif` (640×360, 72 frames, 1.33 MiB) — present |

Capture commands (need a real window; headless rendering is blank):

```shell
godot --path demo --resolution 1280x720 --script res://test/capture.gd
godot --path demo --resolution 1280x720 --script res://test/capture.gd -- --out=demo-02.png --height=150 --back=320 --pitch=-22
godot --path demo --resolution 1280x720 --script res://test/record.gd
python scripts/make_demo_gif.py
```

Suggested additional screenshots (optional for the next release):

1. `BubbleLODManager` in the Create Node dialog / inspector.
2. A close-up of the far-visual band meeting the active pool at the radius.
3. A save/load or diagnostics view.

## Pre-submission checks

1. `release.yml` run finishes green; download `bubble_lod-addon.zip` and
   `SHA256SUMS.txt` from the run (or the GitHub Release for a tag).
2. Open the zip, confirm `addons/bubble_lod/` is the only top-level entry and
   the filtered manifest lists only the shipped platforms (ten entries: debug +
   release × five platforms).
3. Copy `addons/bubble_lod` into a fresh Godot 4.7 project; confirm
   `BubbleLODManager` appears in Create Node and the class reference loads.
4. Run the demo in that project and move the player; confirm activations,
   deactivations and the far band.
5. Submit zip + thumbnail + screenshots; fill min/max Godot version and confirm
   the free price and the AI disclosure.

**Current validation status (2026-12-22):** non-publishing release workflow run
`51117300946` on `main` at `9a712fd` compiled both debug and release libraries
for all five targets (Linux x86_64, Windows x86_64, macOS universal, Android
arm64, Web single-threaded wasm32) and packaged and checksummed the
ten-library ZIP: 3,725,486 bytes, SHA-256
`6b5e1e2f1a35c4f5c7a6726463d0cc3a4116f56abedee22ed8d47fa934b9c993`, 19 entries,
10/10 manifest libraries matching the platform build artifacts, no unwanted
build files, and packaged Markdown validation OK (20 local links across 8
files). Windows x86_64 checks with Godot 4.7.2-stable against that exact
artifact passed: fresh-install probe, 249/249 checks against the artifact
release DLL, and an exported-release headless probe (`debug_stats()` 9 keys,
`get_stage_profile()` 37 keys). The tag-only release step was skipped, so no
tag or GitHub Release was created. Linux, macOS, Android, Web and hybrid
release runtime were **not** tested; human install, Android/Web exported
runtime and macOS hardware gates remain tracked in issues #1, #2 and #4. See
`docs/evidence/2026-12-22-release-candidate/SUMMARY.md`.

Latest historical release pass (2026-12-09, tag `v0.1.1`, run `48263469793`): zip
3,187,449 bytes (3.04 MiB), ten manifest entries present, SHA-256
`25f92bfd03602f485ec469d0327dcc20a08bff999bb15abd93dd2a4e1b722568`
matched, and a fresh-project probe registered the class and returned an empty
`debug_stats()` snapshot with Godot 4.7.2.

Install test (2026-12-12, run `48975278677`): the published zip was extracted
into a brand-new project on clean Ubuntu and Windows runners, and both reported
`[install-test] PASS: BubbleLODManager registered; debug_stats() returned 9 keys`.
This is CI, not a human install; the human gates are listed in
[`publishing.md`](publishing.md).
