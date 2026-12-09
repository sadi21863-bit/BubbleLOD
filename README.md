# BubbleLOD — simulation LOD for Godot 4.7

[![CI](https://github.com/sadi21863-bit/BubbleLOD/actions/workflows/ci.yml/badge.svg)](https://github.com/sadi21863-bit/BubbleLOD/actions/workflows/ci.yml)

`BubbleLOD` is a Godot 4.7 GDExtension that keeps large entity populations cheap by splitting them into simulation tiers. Entities near the focus point are backed by pooled `Node3D`s; everything else exists only in flat numeric arrays advanced at a low fixed rate. A hysteresis proximity bubble moves entities between the two as the focus moves.

**Status: M0–M6 complete; 0.1.0 packaged.** Implemented: the `BubbleLODManager` class, the SoA entity store, the C++ fixed-rate tick, per-archetype pooling with an optional hard cap, activation/deactivation with hysteresis and budget, the external-deletion watchdog, pause/time-scale gating, versioned save/load with checksums and fuzzing, a public velocity API, `focus_lost` handling, a per-archetype `MultiMeshInstance3D` far-visual band, the debug/introspection API, the headless T1–T19 suite, a demo debug overlay, and the Asset Store packaging pipeline (debug + release libraries for five platforms in one zip).

**Verified locally (2026-12-05/09):** both profiles built with MinGW-w64 GCC 16.2.0 + SCons 4.11.1 and passed the full T1–T19 suite with **0 failures** under **Godot 4.7.2-stable** headless. The same suite also passes on **Godot 4.8 RC 2** (Windows editor). This includes save/load round-trip, parser fuzzing, corruption rejection, pool-cap, time-scale, velocity-integration, focus-loss, and far-band tests. The hybrid profile linked the Rust 1.99.1 GNU staticlib. The demo scene boots headlessly with 10,000 moving entities and reports roughly 0.5–1.5 ms per simulation tick (warm; the first far-visual tick includes MultiMesh setup).

**CI (2026-12-09):** the GitHub Actions matrix is green — all seven build legs (Linux/Windows/macOS/Android/Web `cpp`, plus Linux/Windows `hybrid`), both Ubuntu/Windows smoke tests, the **Godot 4.8 RC 2** compatibility smoke test, and a dedicated **MSVC** build-and-test leg on `windows-latest`. The web leg builds `threads=no` for Godot's default single-threaded export. [`release.yml`](.github/workflows/release.yml) builds debug and release libraries for the five shipped platforms, packages the Asset Store zip, and attaches it plus `SHA256SUMS.txt` to the `v0.1.0` GitHub Release.

## Screenshots

![30,000 wanderers with the active bubble and far-visual band](demo/screenshots/demo-01.png)

![Activation and deactivation rings](demo/screenshots/demo-02.png)

## Quick start

Add a `BubbleLODManager` child next to your player node, then register one scene per entity type and spawn entities:

```gdscript
extends Node3D

@onready var sim: BubbleLODManager = $SimManager

func _ready() -> void:
    sim.player_path = ^"../Player"            # the focus follows this Node3D
    sim.register_archetype("wanderer", preload("res://Wanderer.tscn"), 256)

    for i in 10_000:
        var pos := Vector3(randf_range(-1000, 1000), 0, randf_range(-1000, 1000))
        var handle := sim.spawn("wanderer", pos, randf() * TAU)
        sim.set_entity_velocity(handle, Vector3(randf_range(-2, 2), 0, randf_range(-2, 2)))
```

The manager ticks itself in `_physics_process()`. Entities inside `activate_radius` receive pooled nodes; entities outside stay in flat arrays and integrate their velocity at `sim_tick_hz`. Active nodes are authoritative — move them from your own gameplay code, or connect `entity_activated` to attach logic. The optional far-visual band mirrors frozen entities up to `far_visual_radius` in one `MultiMeshInstance3D` per archetype, using the first `MeshInstance3D` found in the archetype scene.

See [`docs/api.md`](docs/api.md) for the full property/method/signal reference and [`docs/architecture.md`](docs/architecture.md) for the tier model and save format.

## Repository layout

| Path | Contents |
| --- | --- |
| `src/` | C++ GDExtension sources: registration, `BubbleLODManager`, `SimState` (SoA + cold slab), `bubble_lod_config.h` profile seam |
| `doc_classes/` | `BubbleLODManager.xml` class reference, compiled into the extension for the editor help |
| `scripts/` | `build_and_test.ps1` (build + headless suite), `package_addon.ps1` (Asset Store zip), and `generate_brand_assets.py` |
| `assets/` | `thumbnail.png` (1280×720, 16:9) and `icon.png` (512×512) for the Asset Store/Library listing |
| `rust/` | `bubble_lod_core` static library (Rust edition 2024); used only by `simulation_profile=hybrid` |
| `demo/` | Godot demo project: 10k-wanderer driver (`main.tscn`, `performance_tracker.gd`), debug overlay (`debug_overlay.gd`), `Wanderer.tscn`, headless suite in `demo/test/` |
| `demo/bin/bubble_lod.gdextension` | Extension manifest; libraries are copied to `demo/bin/<platform>/` |
| `docs/` | [`docs/api.md`](docs/api.md) and [`docs/architecture.md`](docs/architecture.md) |
| `plan/` | Canonical design: [`plan/bubble_lod_plan_v2.md`](plan/bubble_lod_plan_v2.md) |
| `godot-cpp/` | Official Godot C++ bindings, as a git submodule |
| `SConstruct`, `CMakeLists.txt` | SCons build (primary, both profiles) and CMake alternative (C++ profile only) |
| `.github/workflows/` | `ci.yml` (build matrix + smoke tests), `release.yml` (tagged Asset Store zip), `make_build.yml` (manual all-platform packaging) |

## Prerequisites

- **MSVC 2022 Build Tools** with the **Desktop development with C++** workload and a Windows SDK.
- **Python 3 + SCons.** If `scons` is not on `PATH`, invoke it as `python -m SCons`.
- **Godot 4.6+** (CI and the demo are tested against **4.7.2-stable**) to run the demo project and the headless tests.
- **Rust 1.85+** only for the optional `simulation_profile=hybrid` build (`rust/Cargo.toml` uses edition 2024).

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

## Packaging the addon

After building one or more platforms, create an Asset Library-style zip:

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
```

The script copies only platform directories that exist and rewrites the manifest to list only libraries actually present in the zip, as the Asset Store requires. Build every variant you advertise before packaging; `-Platform all` includes every built platform in one zip.

## Running the headless tests

On Linux, headless `--script` does not scan for `.gdextension` manifests. Create the extension list that an editor import would normally write:

```shell
mkdir -p demo/.godot
printf 'res://bin/bubble_lod.gdextension\n' > demo/.godot/extension_list.cfg
```

Then run the suite:

```shell
godot --path demo --headless --script res://test/run_tests.gd
```

The suite prints `[PASS]`/`[FAIL]` per check and exits non-zero on any failure, so it works as a regression gate. It drives transitions explicitly through `debug_set_focus()` + `debug_force_tick()`; T15 awaits real frames to exercise the pause/time-scale gate.

For a scale measurement, run the benchmark (100k entities by default; `--no-far` disables the MultiMesh band):

```shell
godot --path demo --headless --script res://test/benchmark.gd
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --no-far
```

The script reports spawn cost, p50/p95 tick times, and band counts; the recorded envelope is in [`docs/architecture.md`](docs/architecture.md#performance-envelope).

`demo/test/determinism.gd` checks that the C++ and Rust tick cores agree: it advances 1,000 frozen entities for 10,000 ticks with no focus and prints an FNV-1a hash of the final positions and velocities. Run it against each build; the hash must match.

```shell
godot --path demo --headless --script res://test/determinism.gd
```

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) builds a matrix of platforms (Linux, Windows, macOS, Android, Web) × `simulation_profile` (`cpp`, `hybrid`). `hybrid` is only exercised for native Linux and Windows, because the current SConstruct builds the Rust staticlib for the host triple; Android, web and macOS-universal cross-builds are a later cross-compilation task. The `hybrid` rows are marked `continue-on-error`. The `cpp` artifacts are then loaded by a smoke-test job on **Ubuntu and Windows** running **Godot 4.7.2-stable** with the command above. A dedicated leg also runs the suite on **Godot 4.8 RC 2**. [`release.yml`](.github/workflows/release.yml) builds `template_debug` and `template_release` libraries for the five shipped platforms and packages the Asset Store zip on a `v*` tag. [`make_build.yml`](.github/workflows/make_build.yml) is the manual, all-platform packaging workflow.

## Documentation

- [`docs/api.md`](docs/api.md) — GDScript-facing reference: properties, methods, signals, handles, state dictionaries.
- [`docs/architecture.md`](docs/architecture.md) — tier model, data layout, lifecycle, pooling, watchdog, tick loop, build profiles, far-visual band, persistence.
- [`docs/publishing.md`](docs/publishing.md) — release checklist, addon packaging, CI status.
- [`docs/asset-store-listing.md`](docs/asset-store-listing.md) — ready-to-paste store copy, media checklist and submission checks.
- [`CHANGELOG.md`](CHANGELOG.md) — release history, starting with 0.1.0.
- [`plan/bubble_lod_plan_v2.md`](plan/bubble_lod_plan_v2.md) — canonical design and milestone plan.
