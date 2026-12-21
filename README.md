# BubbleLOD — simulation LOD for Godot 4.7

[![CI](https://github.com/sadi21863-bit/BubbleLOD/actions/workflows/ci.yml/badge.svg)](https://github.com/sadi21863-bit/BubbleLOD/actions/workflows/ci.yml)

BubbleLOD keeps large numbers of simple 3D objects cheap in Godot: objects near the player are real nodes, and everything else is simulated as plain numbers instead of scene nodes.

![BubbleLOD demo: 10,000 wanderers with the active bubble and far-visual band](demo/screenshots/demo.gif)

## The problem

A Godot scene with tens of thousands of `Node3D`s costs a lot even when nothing is happening. A crowd, an RTS army, a bullet-hell pattern, or a field of props only needs full nodes for the objects close to the camera and the player. The rest still need to move and persist, but they do not need to be in the scene tree.

## What it does

BubbleLOD moves each entity between two tiers as the focus point moves:

- **Active bubble.** Entities within `activate_radius` (default 150 m) get a pooled `Node3D`, so animation, physics, scripts and signals work normally.
- **Frozen field.** Everything outside exists only in flat numeric arrays and advances on a fixed tick (default 30 Hz). No nodes, no scene-tree cost.
- **Far-visual band (optional).** Frozen entities up to `far_visual_radius` are mirrored into one `MultiMeshInstance3D` per visible static `MeshInstance3D` in the archetype scene, so distant crowds stay visible without per-entity nodes.

A hysteresis pair (`deactivate_radius` above `activate_radius`) prevents churn when the player moves along the boundary, and activation is budgeted per tick.

**BubbleLOD is 3D only.** It is built on `Node3D` and `MultiMeshInstance3D` and does not support 2D scenes.

## Features

- Focus-driven swaps between pooled nodes and flat arrays, with configurable hysteresis and a per-tick activation budget.
- Per-archetype pools, an optional global `pool_max_size`, and `pool_exhausted` instead of silent allocation.
- Pooled-node lifecycle hooks and data-only per-entity payloads, so game-owned state can survive pool reuse and save/load.
- Fixed-rate frozen kinematics with SceneTree-pause and `time_scale == 0` gating.
- One MultiMesh far-band layer per visible static `MeshInstance3D` (one for the common single-mesh archetype), each updated through one full packed-buffer `set_buffer()` call per affected layer.
- Far-band clean fast path and incremental dirty updates: unchanged ticks skip far scans, transforms/bounds, uploads and AABB/visibility work; moving far members are refreshed in place while each affected layer still uploads its full packed buffer.
- Optional authored far-visual proxy meshes via `far_proxies` (relative source `NodePath` -> `Mesh` map), with source-authoritative materials/overlays, proxy-derived bounds, atomic validation and source fallback per unmapped layer.
- Optional stage profiling via `set_profiling_enabled()` and `get_stage_profile()`: the returned Dictionary contains the original 13 keys plus 24 additive Phase 2B-3 keys (37 total) for detailed far-band timings and work counters.
- Versioned binary save/load with magic, size and FNV-1a checksum validation, atomic writes, and fuzz-tested rejection of corrupt files.
- Signals: `entity_activated`, `entity_deactivated`, `pool_exhausted`, `focus_lost`.
- `get_state()`, `query_radius()` and `debug_stats()` for tooling, plus a demo scene with a debug overlay.
- Optional Rust tick core (`simulation_profile=hybrid`), verified bit-identical to the C++ path with a hash-based determinism test.

## Screenshots

30,000-entity capture from `demo/test/capture.gd` (the playable demo defaults to 10,000):

![30,000 wanderers with the active bubble and far-visual band](demo/screenshots/demo-01.png)

Activation and deactivation rings around the moving focus point:

![Activation and deactivation rings](demo/screenshots/demo-02.png)

## Quick start

1. Download `bubble_lod-addon.zip` from the [latest release](https://github.com/sadi21863-bit/BubbleLOD/releases/latest) and unzip it.
2. Copy `addons/bubble_lod` into your Godot project, next to `project.godot`.
3. Reload the project in Godot. `BubbleLODManager` now appears in **Create New Node**.
4. Add a `BubbleLODManager` child next to your player node, then register one scene per entity type and spawn entities:

```gdscript
extends Node3D

@onready var sim: BubbleLODManager = $SimManager

func _ready() -> void:
    sim.player_path = ^"../Player"            # the focus follows this Node3D
    sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256)
    # Optional: use authored lower-detail meshes only in the far band.
    # sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256, {
    #     NodePath("."): preload("res://WandererFarProxy.tres"),
    # })

    for i in 10_000:
        var pos := Vector3(randf_range(-1000, 1000), 0, randf_range(-1000, 1000))
        var handle := sim.spawn("wanderer", pos, randf() * TAU)
        sim.set_entity_velocity(handle, Vector3(randf_range(-2, 2), 0, randf_range(-2, 2)))
```

5. Run the scene. The manager ticks itself in `_physics_process()`.

Entities inside `activate_radius` receive pooled nodes; entities outside stay in flat arrays and integrate their velocity at `sim_tick_hz`. Active nodes are authoritative - move them from your own gameplay code, or connect `entity_activated` to attach logic. The optional far-visual band mirrors frozen entities up to `far_visual_radius` with one `MultiMeshInstance3D` per visible static `MeshInstance3D` in the archetype scene, preserving each mesh's accumulated relative transform and surface materials; bounds come from the transformed mesh extents. An optional fourth `far_proxies` dictionary to `register_archetype()` can replace distant layers with authored lower-detail meshes while active nodes keep the original scene and unmapped layers fall back to source; see [`docs/api.md`](docs/api.md). Hidden meshes are skipped; skinned/animated deformation, blend shapes, and non-mesh visuals are not represented in the far band.

See [`docs/api.md`](docs/api.md) for the full property/method/signal reference and [`docs/architecture.md`](docs/architecture.md) for the tier model and save format. [`docs/quickstart.md`](docs/quickstart.md) is the longer walkthrough: archetypes, handles, tuning and what to expect.

## Supported platforms

The release zip contains both debug libraries (loaded by the Godot editor) and release libraries (loaded by exported games) for:

| Platform | Architecture | Notes |
| --- | --- | --- |
| Windows | x86_64 | MSVC and MinGW builds are both verified in CI |
| Linux | x86_64 | |
| macOS | universal (x86_64 + arm64) | one fat `.dylib` |
| Android | arm64 | |
| Web | wasm32 | single-threaded only (`.nothreads` keys) |

Other architectures are listed in the source manifest, but only the platforms above are built and shipped. The optional Rust core (`simulation_profile=hybrid`) is a source build for native Linux and Windows; no hybrid binaries are included in the zip.

## Godot versions

- **Minimum: Godot 4.6** (`compatibility_minimum` in the extension manifest).
- **Tested: Godot 4.7.2-stable** (CI, demo and the headless suite).
- **Also verified: Godot 4.6-stable and 4.8-stable** — the library shipped in v0.1.1 passes the full T1–T19 suite on both, and dedicated CI smoke legs run the suite at each end of the range.
- godot-cpp API baseline is 4.3, kept conservative on purpose.

## Performance

Headless CPU measurements (Godot 4.7.2, Windows, single precision, 100,000 entities, 512-node pool, 240 forced ticks):

| Mode | Median tick | p95 tick |
| --- | --- | --- |
| Frozen integration only | 0.8 ms | 9.3 ms |
| Full tick, far band off | 4.1 ms | 70.7 ms |
| Full tick, far band on | 12.1 ms | 65.1 ms |

Spawning 100k entities takes roughly 0.15–0.3 s. The 10k demo scene reports about 0.5–1.5 ms per tick (warm; the first far-visual tick includes MultiMesh setup). The CPU model of the development laptop was not recorded. These are desktop numbers on an old laptop CPU, not mobile ones: 100k is beyond the recommended count for a 60 Hz tick on the target Android hardware.

Run the benchmark yourself with the commands in [`docs/performance.md`](docs/performance.md); the recorded envelope is in [`docs/architecture.md`](docs/architecture.md#performance-envelope). Results from other devices are collected in issue [#5](https://github.com/sadi21863-bit/BubbleLOD/issues/5).

Phase 2B-3 adds a far-band clean fast path and incremental dirty updates. In `template_debug` headless measurements on one documented Windows laptop host (median across three trials per cell), unchanged 50,000-entity frozen-far ticks fell from 10.247 ms to 0.652 ms median for single-mesh (-93.6%) and from 18.846 ms to 0.770 ms for multi-mesh (-95.9%). Moving dirty members are rewritten in place, but each affected layer still uploads its full packed buffer (no partial GPU range upload exists in the MultiMesh API). Worst-case continuous-focus workloads that invalidate focus every tick still take the full-rebuild path and measured slower on that host (+8.56–17.45% debug, +3.28–7.91% release; the 10k multi release result was inconclusive). These are single-host measurements, not general performance guarantees; see [`docs/performance.md`](docs/performance.md) for methodology and qualifiers.

A separate windowed rendered benchmark measures actual frame pacing, CPU/GPU split, draw calls, validated rendered instances, MultiMesh layers and memory on a controlled scene. The repository reports `docs/rendered-benchmark-2026-12-18.md` and `docs/far-visual-proxies-2026-12-19.md` record the 2026-12-18 Forward+ matrix and 2026-12-19 source-vs-authored-proxy measurements (with raw evidence under `docs/evidence/`); [`docs/performance.md`](docs/performance.md) summarizes the measurement definitions and limitations.

## When not to use BubbleLOD

- **2D games.** The manager works on `Node3D` only.
- **Scenes that need every entity to be a real node at all times** (for example, per-entity `Area3D` overlap checks across the whole population).
- **Work that must run off the main thread.** The tick is single-threaded and main-thread.

Known limitations, copied from [`docs/architecture.md`](docs/architecture.md#known-limitations):

- **No GECS or OWDB adapters.** The manager is the sole owner of entity state.
- **No prewarm / fast-travel pass.** Activation is limited to the normal per-tick budget.
- **`pool_max_size` counts parked nodes on demand.** Stale `ObjectID`s for externally freed parked nodes are discarded on acquisition; the cap itself is checked only when a pool is empty and growth is allowed.
- **Reserved fields.** `health` is fixed at 100 and `target` is unused.
- **Budget naming.** `spawn_budget_per_frame` is enforced per simulation tick; up to 4 ticks per physics frame means up to 4× the budget in one frame.
- **Immutable archetypes.** An archetype name is bound to the `PackedScene` resource first registered; replacing it is refused. Register a new name for a different scene.
- **Game-owned state needs hooks.** Pooled-node reuse resets the root transform (to baseline plus slot position/yaw), visibility, and process mode; script fields, child nodes, animation, and physics state must be reset/restored/captured through the lifecycle hooks and data-only payloads.
- **Payloads are data-only and share the save-size cap.** Entity payloads cannot contain Objects, Callables, Signals, RIDs, or cyclic containers, and the entire snapshot (including payloads) must stay under the 512 MiB `load_world()` limit; there is no separate per-payload limit.
- **Far visuals are static meshes.** Every visible static `MeshInstance3D` in the archetype scene is rendered with its accumulated relative transform and surface materials; hidden meshes are skipped. Skinned/animated deformation, blend shapes, particles/CSG and other non-mesh visuals are not represented, and far instances cast no shadows or GI. Optional `far_proxies` can replace distant layers with authored lower-detail meshes while active nodes keep the original scene.
- **Non-finite inputs are handled defensively.** Non-finite focus hides far visuals, non-finite positions/yaw are excluded from far membership, and active entities with non-finite positions deactivate. NaN inputs are tested; ±Infinity follows the same finite-check paths but is not separately exercised.
- **External far-layer mutation is limited.** Freeing/queue-freeing a layer node or toggling its local visibility is recovered; reparenting or detaching live layer nodes, ancestor hiding, and arbitrary MultiMesh/mesh/material replacement are unsupported and not automatically repaired.

Active nodes are authoritative: the manager reads their transforms and never moves them while they are active. Frozen entities are integrated from their velocity plane. Save format is version 2; version 1 snapshots remain readable, and files with a bad magic or unsupported version are rejected. See [`docs/api.md`](docs/api.md#state-hooks-and-payloads) for the lifecycle hooks, transform ownership, and payload contract.

## Community and support

- Questions, usage help and project showcases: [GitHub Discussions](https://github.com/sadi21863-bit/BubbleLOD/discussions)
- Bug reports and feature requests: [Issues](https://github.com/sadi21863-bit/BubbleLOD/issues)
- Contributing: [CONTRIBUTING.md](https://github.com/sadi21863-bit/BubbleLOD/blob/main/CONTRIBUTING.md) · Security reports: [SECURITY.md](https://github.com/sadi21863-bit/BubbleLOD/blob/main/SECURITY.md)

## License

MIT — see [`LICENSE.md`](LICENSE.md). The addon zip also ships `THIRD_PARTY_NOTICES.md` for godot-cpp.

<!-- addon-readme-end -->

## Repository layout

| Path | Contents |
| --- | --- |
| `src/` | C++ GDExtension sources: registration, `BubbleLODManager`, `SimState` (SoA + cold slab), `bubble_lod_config.h` profile seam |
| `doc_classes/` | `BubbleLODManager.xml` class reference, compiled into the extension for the editor help |
| `scripts/` | `build_and_test.ps1` (build + headless suite), `package_addon.ps1` (Asset Store zip), and `generate_brand_assets.py` |
| `tools/` | `run_rendered_benchmark.py` (sequential fresh-trial windowed benchmark runner) and `summarize_rendered_benchmark.py` (trial medians/ranges and Markdown/JSON tables) |
| `assets/` | `thumbnail.png` (1280×720, 16:9) and `icon.png` (512×512) for the Asset Store listing |
| `rust/` | `bubble_lod_core` static library (Rust edition 2024); used only by `simulation_profile=hybrid` |
| `demo/` | Godot demo project: 10k-wanderer driver (`main.tscn`, `performance_tracker.gd`), debug overlay (`debug_overlay.gd`), `Wanderer.tscn`, headless suite and windowed `rendered_benchmark.gd` in `demo/test/` |
| `demo/bin/bubble_lod.gdextension` | Extension manifest; libraries are copied to `demo/bin/<platform>/` |
| `docs/` | User and contributor documentation: [`quickstart.md`](docs/quickstart.md), [`api.md`](docs/api.md), [`architecture.md`](docs/architecture.md), [`install.md`](docs/install.md), [`performance.md`](docs/performance.md), [`publishing.md`](docs/publishing.md), [`asset-store-listing.md`](docs/asset-store-listing.md) |
| `plan/` | Canonical design: [`plan/bubble_lod_plan_v2.md`](plan/bubble_lod_plan_v2.md) |
| `godot-cpp/` | Official Godot C++ bindings, as a git submodule |
| `SConstruct`, `CMakeLists.txt` | SCons build (primary, both profiles) and CMake alternative (C++ profile only) |
| `.github/workflows/` | `ci.yml` (build matrix + smoke tests), `release.yml` (tagged release build and Asset Store zip), `make_build.yml` (manual all-platform build), `install-test.yml` (loads a published zip in a fresh project) |

## Prerequisites

- **MSVC 2022 Build Tools** with the **Desktop development with C++** workload and a Windows SDK.
- **Python 3 + SCons.** If `scons` is not on `PATH`, invoke it as `python -m SCons`.
- **Godot 4.6+** (CI and the demo are tested against **4.7.2-stable**) to run the demo project and the headless tests.
- **Rust 1.85+** only for the optional `simulation_profile=hybrid` build (`rust/Cargo.toml` uses edition 2024).
- **Emscripten** only for building the web library.

## Building

Initialize the bindings submodule first:

```shell
git submodule update --init --recursive godot-cpp
```

Default C++ profile (this is `simulation_profile=cpp`, the default):

```shell
python -m SCons target=template_debug precision=single
```

MinGW-w64 is supported as an alternative to MSVC; put its `bin/` on `PATH` and pass `use_mingw=yes` (this is how the local verification above was run):

```shell
python -m SCons target=template_debug precision=single use_mingw=yes
```

Optional hybrid profile — builds `rust/Cargo.toml` with `cargo build --release`, then links the static library and the per-platform Rust runtime libraries:

```shell
python -m SCons target=template_debug precision=single simulation_profile=hybrid
```

The hybrid profile was verified locally on Windows x86_64 with the GNU Rust toolchain and MinGW-w64, and the Rust core has unit tests for integration, null/zero-count safety, and the version probe:

```shell
cargo test --release --manifest-path rust/Cargo.toml
```

Profile flags are applied to a clone of the godot-cpp environment, so switching `simulation_profile` recompiles only `src/*.cpp` and relinks; godot-cpp is not rebuilt.

For Web, build with `threads=no` to match Godot's default single-threaded export and the manifest's `.nothreads` keys:

```shell
python -m SCons target=template_release platform=web arch=wasm32 precision=double threads=no
```

The resulting library is written to `demo/bin/<platform>/`, which is where `demo/bin/bubble_lod.gdextension` looks for it. Example on Windows x86_64:

```text
demo/bin/windows/bubble_lod.windows.template_debug.x86_64.dll
```

**Precision warning:** the official Godot editor binary is a **single-precision debug** build, so the loader resolves keys such as `windows.x86_64.single.debug`. Use `precision=single target=template_debug` when you want to open the demo in the editor; a `precision=double` or `template_release` library will not be loaded by the stock editor.

### Run the demo

Build a single-precision debug library for your platform (above), then open `demo/project.godot` in Godot and press **F5**. The demo spawns 10,000 wanderers and orbits the focus point so activations and deactivations keep happening. The overlay shows active/frozen counts and the tick time.

## Packaging the addon

After building one or more platforms, create an Asset Store zip:

```powershell
.\scripts\package_addon.ps1 -Platform windows
```

The result is `dist/bubble_lod-addon-windows.zip` with:

```text
addons/bubble_lod/bubble_lod.gdextension
addons/bubble_lod/<platform>/...
addons/bubble_lod/LICENSE.md
addons/bubble_lod/THIRD_PARTY_NOTICES.md
addons/bubble_lod/README.md
addons/bubble_lod/docs/api.md
addons/bubble_lod/docs/architecture.md
addons/bubble_lod/docs/install.md
addons/bubble_lod/docs/performance.md
addons/bubble_lod/docs/quickstart.md
```

The packaged README contains only the user-facing part of this file (everything above the `addon-readme-end` marker), so it does not link to build scripts or internal docs. The script copies only platform directories that exist and rewrites the manifest to list only libraries actually present in the zip, as the Asset Store requires. Build every variant you advertise before packaging; `-Platform all` includes every built platform in one zip.

## Running the headless tests

Headless `--script` does not scan for `.gdextension` manifests on Linux or Windows. Create the extension list that an editor import would normally write:

```shell
mkdir -p demo/.godot
printf 'res://bin/bubble_lod.gdextension\n' > demo/.godot/extension_list.cfg
```

Then run the suite:

```shell
godot --path demo --headless --script res://test/run_tests.gd
```

The suite prints `[PASS]`/`[FAIL]` per check and exits non-zero on any failure, so it works as a regression gate. It drives transitions explicitly through `debug_set_focus()` + `debug_force_tick()`; T15 awaits real frames to exercise the pause/time-scale gate. A script that fails to parse never runs and Godot still exits 0, so CI also asserts the `TESTS PASS` line in the output.

For a scale measurement, run the benchmark (100k entities by default; `--no-far` disables the far-visual band, `--archetype=multi` uses the two-mesh test archetype, and `--profile` prints per-tick stage timings):

```shell
godot --path demo --headless --script res://test/benchmark.gd
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --no-far
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --archetype=multi --profile
godot --path demo --headless --script res://test/benchmark_registration.gd
```

The script reports spawn cost, p50/p95/p99/max/mean tick times, band counts, and (with `--profile`) stage timings through `get_stage_profile()`. The recorded envelope is in [`docs/architecture.md`](docs/architecture.md#performance-envelope); the 2026-12-18 multi-count baseline and profiler data are in [`docs/benchmark-baseline-2026-12-18.md`](docs/benchmark-baseline-2026-12-18.md).

`demo/test/determinism.gd` checks that the C++ and Rust tick cores agree: it advances 1,000 frozen entities for 10,000 ticks with no focus and prints an FNV-1a hash of the final positions and velocities. Run it against each build; the hash must match.

```shell
godot --path demo --headless --script res://test/determinism.gd
```

The far-visual parity check needs a real rendering context (do not pass `--headless`). It renders three archetype cases active and then in the far band and compares layer transforms, mesh-extent custom AABBs, and viewport pixels:

```shell
godot --path demo --rendering-driver opengl3 --resolution 480x360 --audio-driver Dummy --script res://test/far_visual_parity.gd
```

## Verification and CI

**Verified locally (2026-12-05/09 and 2026-12-12):** both profiles built with MinGW-w64 GCC 16.2.0 + SCons 4.11.1 and passed the full T1–T19 suite with **0 failures** under **Godot 4.7.2-stable** headless. The same suite also passes on **Godot 4.6-stable** and **Godot 4.8-stable** (Windows editors); on 4.6 it also passes with the locally built 4.7 library and the demo project unmodified. This includes save/load round-trip, parser fuzzing, corruption rejection, pool-cap, time-scale, velocity-integration, focus-loss, and far-band tests. The hybrid profile linked the Rust 1.99.1 GNU staticlib. The demo scene boots headlessly with 10,000 moving entities.

**Lifecycle, far-visual and profiler work verified locally (2026-12-17/18):** the suite now runs T1–T26 (**167 checks, 0 failures**) under **Godot 4.7.2-stable** headless on Windows x86_64 with a MinGW-w64 `template_debug` build. The same build also passes T1–T26 on **Godot 4.6-stable** and **Godot 4.8-stable**. The checks cover pooled-node capture/reset/restore hooks, root baseline reset across reuse, the data-only payload API and save/load round trips, version 1 snapshot compatibility, corrupt payload rejection, hook re-entrancy refusal, immutable archetype re-registration, far-visual layer transforms, baked materials and mesh-extent bounds, external deletion of `PoolRoot`/far-layer nodes, non-uniform-baseline yaw preservation, and optional stage profiling. The windowed `far_visual_parity.gd` check also passes with zero differing pixels on all three Godot versions for nested offsets/rotations/scales, multiple material surfaces, multiple mesh children and a large offset mesh. The CPU baseline/profiler report and the determinism hash (`-5838515512877347396`) are recorded in [`docs/benchmark-baseline-2026-12-18.md`](docs/benchmark-baseline-2026-12-18.md).

**Phase 2B authored far-proxy work verified locally (2026-12-19):** the suite now runs T1-T27 (**205 checks, 0 failures**) on **Godot 4.7.2-stable** headless (cpp and hybrid `template_debug` builds, MinGW-w64 GCC 16.2.0) and on **Godot 4.6-stable** and **Godot 4.8-stable**. T27 adds 38 checks for authored per-layer proxies, strict relative `NodePath` validation, source-authoritative materials including null clearing, `material_overlay`, proxy bounds, normalized re-registration idempotence/rejection, and save/load into proxy and no-proxy registrations. The separate `far_proxy_parity.gd` windowed check passes 7/7 cases with zero differing pixels on Forward+, Mobile and Compatibility (and Forward+ on Godot 4.6/4.8); the unchanged source-mesh parity check passes 4/4 cases with zero differing pixels on all three backends. cpp and hybrid determinism hashes match (`-5838515512877347396`). The Phase 2B rendered benchmark report and raw evidence are in [`docs/far-visual-proxies-2026-12-19.md`](docs/far-visual-proxies-2026-12-19.md) and [`docs/evidence/2026-12-19-far-visual-proxies/`](docs/evidence/2026-12-19-far-visual-proxies/summary.md).

**Phase 2B-3 far-band clean fast path, dirty tracking and profiling merged (2026-12-21):** the headless suite runs T1-T28 (**249 checks, 0 failures**; T28 adds 39 checks) in retained local logs as C++ `template_debug` runtime coverage on Godot 4.6, 4.7.2 and 4.8, plus hybrid `template_debug` coverage on Godot 4.7.2 only; post-merge CI run `50789081534` passed all 14 jobs. The non-publishing release workflow run `50807394930` built both debug and release libraries for Linux x86_64, Windows x86_64, macOS universal, Android arm64 and single-threaded Web wasm32, packaged the ten-library addon zip, and passed Windows-only fresh-install and exported-release smoke checks (`docs/evidence/2026-12-21-release-readiness/`). Production code was unchanged after `d99f0ce`; the only script-visible API change is `get_stage_profile()`'s additive 24 keys (37 total), and release notes must disclose the non-finite behavior, external layer limits and measured continuous-focus slowdown. Linux/macOS/Android/Web runtime, release-configured hybrid runtime, and final published-release checks remain open; release remains blocked.

**CI (2026-12-12):** the GitHub Actions matrix is green (run `48994555468`) — all seven build legs (Linux/Windows/macOS/Android/Web `cpp`, plus Linux/Windows `hybrid`), both Ubuntu/Windows smoke tests, the **Godot 4.6-stable** and **Godot 4.8-stable** compatibility smoke legs, and a dedicated **MSVC** build-and-test leg on `windows-latest`. All five smoke legs print `TESTS PASS (0 failures)`. A separate `install-test` workflow loads the published `v0.1.1` zip in a brand-new project on clean Ubuntu and Windows runners.

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) builds a matrix of platforms (Linux, Windows, macOS, Android, Web) × `simulation_profile` (`cpp`, `hybrid`). `hybrid` is only exercised for native Linux and Windows, because the current SConstruct builds the Rust staticlib for the host triple; Android, web and macOS-universal cross-builds are a later cross-compilation task. The `hybrid` rows are marked `continue-on-error`, but the recorded run had both hybrid legs pass. The `cpp` artifacts are then loaded by a smoke-test job on **Ubuntu and Windows** running **Godot 4.7.2-stable** with the command above. A dedicated leg also runs the suite on **Godot 4.6-stable** and **Godot 4.8-stable**, and a separate job builds and tests with **MSVC** on `windows-latest`. [`release.yml`](.github/workflows/release.yml) builds `template_debug` and `template_release` libraries for the five shipped platforms, packages the Asset Store zip, and attaches it plus `SHA256SUMS.txt` to a GitHub Release only when triggered by a `v*` tag; manual dispatch is a non-publishing build/package validation. [`make_build.yml`](.github/workflows/make_build.yml) is the manual, all-platform build that uploads per-target artifacts.

## Documentation

- [`docs/quickstart.md`](docs/quickstart.md) — walkthrough: manager, archetypes, spawn, tuning, next steps.
- [`docs/install.md`](docs/install.md) — install, upgrade, uninstall and troubleshooting for the release zip.
- [`docs/api.md`](docs/api.md) — GDScript-facing reference: properties, methods, signals, handles, state dictionaries, lifecycle hooks/payloads and far-visual contract.
- [`docs/architecture.md`](docs/architecture.md) — tier model, data layout, lifecycle, pooling, watchdog, tick loop, build profiles, far-visual band, persistence.
- [`docs/performance.md`](docs/performance.md) — how to run the benchmark and where the recorded numbers come from.
- [`docs/benchmark-baseline-2026-12-18.md`](docs/benchmark-baseline-2026-12-18.md) — 2026-12-18 CPU baseline, multi-count matrix, stage profiler and registration measurements.
- [`docs/rendered-benchmark-2026-12-18.md`](docs/rendered-benchmark-2026-12-18.md) - Phase 2A rendered benchmark baseline (source far geometry).
- [`docs/far-visual-proxies-2026-12-19.md`](docs/far-visual-proxies-2026-12-19.md) - Phase 2B authored far-visual proxies and source-vs-proxy rendered benchmark.
- [`docs/publishing.md`](docs/publishing.md) — release checklist, addon packaging, CI status.
- [`docs/asset-store-listing.md`](docs/asset-store-listing.md) — ready-to-paste store copy, media checklist and submission checks.
- [`CHANGELOG.md`](CHANGELOG.md) — release history.
- [`plan/bubble_lod_plan_v2.md`](plan/bubble_lod_plan_v2.md) — canonical design and milestone plan.
