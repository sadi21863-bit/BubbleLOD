# Asset Store listing — BubbleLOD 0.1.1

Ready-to-paste copy for the Godot Asset Store submission. Pricing and the AI
disclosure are already filled in; confirm both against the live form.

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
| Version | 0.1.1 |
| Price | Free — the Store's pricing tab is free-only during the beta (optional donations link) |
| Icon | `assets/icon.png` (512×512) |
| Thumbnail | `assets/thumbnail.png` (1280×720, 16:9) |
| Artifact | `bubble_lod-addon.zip` from the tagged `release.yml` run (one zip, five platforms) |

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
  per-entity nodes.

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
  the common single-mesh archetype), each uploaded with a single `set_buffer()`
  per tick and bounded by the transformed mesh extents.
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
scripts or internal docs), and every link in it resolves inside the zip.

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

## Changelog — 0.1.1

Packaging and documentation release. No API or behaviour changes.

- Added `docs/install.md`, `docs/performance.md` and `docs/README.md`, and
  shipped install and performance docs inside the addon zip.
- Restructured the README (problem, overview, supported platforms, Godot
  versions, performance, limitations, license) and cut the packaged README at
  an explicit marker so it no longer links to files absent from the zip.
- Added `CONTRIBUTING.md`, `SECURITY.md`, issue and pull-request templates,
  and Discussions links.
- Added a clean-runner install test and Godot 4.6-stable and 4.8-stable
  compatibility smoke legs.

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

Suggested additional screenshots (optional for 0.1.1):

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

Latest verified pass (2026-12-09, tag `v0.1.1`, run `48263469793`): zip
3,187,449 bytes (3.04 MiB), ten manifest entries present, SHA-256
`25f92bfd03602f485ec469d0327dcc20a08bff999bb15abd93dd2a4e1b722568`
matched, and a fresh-project probe registered the class and returned an empty
`debug_stats()` snapshot with Godot 4.7.2.

Install test (2026-12-12, run `48975278677`): the published zip was extracted
into a brand-new project on clean Ubuntu and Windows runners, and both reported
`[install-test] PASS: BubbleLODManager registered; debug_stats() returned 9 keys`.
This is CI, not a human install; the human gates are listed in
[`publishing.md`](publishing.md).
