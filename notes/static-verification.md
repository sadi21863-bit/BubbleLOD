# Static verification — BubbleLOD

Date: 2026-10-29
Scope: static audit of `src/` against godot-cpp 4.3 bindings (target runtime Godot 4.7.2), followed by a real local build and headless run.

## Verdict

- Static compile blockers found: **0** (the real builds then caught an access-control issue and an SConstruct runtime error — see "Local build" below, both fixed).
- Include mismatches: **0** (22 distinct `godot_cpp/...` paths)
- API mismatches: **0**
- Local build: **succeeds** with MinGW-w64 GCC 16.2.0 + SCons 4.11.1, for both `simulation_profile=cpp` and `simulation_profile=hybrid`.
- Headless suite: **T1–T19 pass, 0 failures** on Godot 4.7.2-stable with both the C++ and Rust tick cores.
- Rust unit tests: **3 pass** (`cargo test --release`).
- Not verified: MSVC compile/link, CI runners, ABI on macOS/Linux, Rust cross-compilation for Android/web/macOS-universal.

## Local build and runtime verification

Toolchain: portable MinGW-w64 GCC 16.2.0 (WinLibs UCRT POSIX SEH), SCons 4.11.1, Godot 4.7.2-stable win64.

```shell
python -m SCons platform=windows arch=x86_64 target=template_debug precision=single use_mingw=yes -j8
godot --path demo --headless --script res://test/run_tests.gd
```

The first real compile found one access-control blocker that the static audit missed: `_ready()` and `_physics_process()` were declared `protected`. godot-cpp's `Node::register_virtuals()` takes `&T::_ready` / `&T::_physics_process` from the base class, where a protected derived member is not accessible. Both overrides were moved to `public` in `src/bubble_lod_manager.h`; `_notification()` stays protected because it is non-virtual and bound through `GDCLASS`.

The initial headless run also exposed a test-harness issue, not an extension bug: `MainLoop._initialize()` runs before the `SceneTree` root enters the tree, so `Node3D::get_global_transform()` errors and activation positions are wrong. The suite now waits one `process_frame` before running its checks. With both fixes, all T1–T13 checks (the suite at that time) passed and the process exits 0. The 10k-wanderer demo also boots headlessly and reports ~0.5 ms per simulation tick.

### Hybrid (Rust) profile

The optional profile was then built with a portable Rust 1.99.1 `x86_64-pc-windows-gnu` toolchain plus the same MinGW-w64 compiler:

```shell
python -m SCons platform=windows arch=x86_64 target=template_debug precision=single use_mingw=yes simulation_profile=hybrid -j8
cargo test --release --manifest-path rust/Cargo.toml
godot --path demo --headless --script res://test/run_tests.gd
```

This caught a second bug that only exists at SCons runtime: `SConstruct` is `exec`'d by SCons, so `__file__` is undefined. The cargo invocation used `os.path.dirname(os.path.abspath(__file__))` and raised `NameError` before any compilation. It now uses `Dir("#").abspath`, SCons's top-level project directory. After that fix, the Rust staticlib linked into the DLL and the then-current T1–T13 suite passed with 0 failures. The three Rust unit tests cover FROZEN-only integration, null/zero-count no-ops, and the `sim_core_version()` probe.

### M3 additions (2026-12-05)

Implemented and tested:

- `SimState::serialize()` / `deserialize()`: magic `"HYSM"`, version 1, payload size, FNV-1a 64 checksum, per-slot cold metadata + position/velocity planes + free list.
  - T19 caught two pre-release header bugs: the constant encoded `"MSYH"` instead of the documented `"HYSM"`, and the FNV offset basis had a missing digit (`1469598103934665603` instead of `14695981039346656037`). Both are fixed; version-1 snapshots from older builds are rejected by the magic check.
  - `deserialize()` now rejects a claimed capacity larger than the remaining payload can possibly hold (`capacity * 55 > remaining`), before allocating per-slot planes.
- `save_world()` / `load_world()` with full validation before commit; corrupt or version-mismatched files leave the live world untouched.
- ACTIVE slots are written back and serialized as FROZEN, so no nodes are persisted and `save -> load -> save` is byte-identical.
- `pool_max_size` hard cap (0 = unlimited) in `acquire_node()`.
- `simulate_when_paused` plus SceneTree-pause / `Engine.time_scale == 0` gating in `_physics_process()`.
- T12 expanded to a full save/load/corrupt/version round trip, including overwriting an existing save; T14 covers the pool cap; T15 covers time-scale gating across real frames; T16 covers the velocity API and frozen integration; T17 covers `focus_lost` and freeze-all; T18 covers the far-visual band count and disable switch; T19 checks the header magic, mirrors FNV-1a in GDScript, fuzzes 48 truncations/bit flips/overwrites, and rejects a crafted capacity bomb. Suite is now T1–T19, 0 failures.
- `save_world()` now writes a sibling `.tmp`, flushes/closes, and renames over the target; T12 also checks overwrite.
- The far band disables shadows/GI and maintains a `custom_aabb` per archetype. Transforms are written into one growable `PackedFloat32Array` per archetype and uploaded with a single `MultiMesh.set_buffer()`; instance capacity doubles (never shrinks) and `visible_instance_count` hides the unused tail. A Godot 4.7.2 probe confirmed the 3D buffer layout is three basis rows, each followed by its origin component.
- Godot **4.8 RC 2** runs the full T1–T19 suite with the 4.7-built library (Windows local; the Linux CI smoke leg `47763793163` passed T1–T18 before T19 was added).
- Demo debug overlay: activation/deactivation torus rings around the player plus a HUD with active/frozen/churn/sim_ms. It is demo-only GDScript and does not affect the extension.
- `demo/test/benchmark.gd` scale run (Godot 4.7.2 headless, 100k entities, 240 ticks): median 0.8 ms/tick kinematics-only, 4.1 ms/tick full with the far band off, 12.1 ms/tick with it on (6,242 band instances); spawning 100k took ~0.15–0.3 s. Hot scans use the compact `state_codes_` mirror instead of the cold slab, which roughly halved the full tick. Desktop CPU, not representative of mobile.
- `demo/test/determinism.gd`: 1,000 entities advanced 10,000 frozen ticks produce the same FNV-1a position/velocity hash (`-5838515512877347396`) on the cpp and hybrid builds.
- Optional M5 far band: `far_visual_radius` (default 450 m) streams frozen entities between the activate and far radii into one `MultiMeshInstance3D` per archetype. The first `MeshInstance3D` in the archetype scene supplies the mesh/material/scale; band entities remain node-less and are excluded from active/unsynced counts.

### CI (2026-12-06)

The full GitHub Actions matrix is green (run `47636506038`): seven build legs
(Linux/Windows/macOS/Android/Web `cpp`, Linux/Windows `hybrid`). The Ubuntu smoke
test passed T1–T18 in that run; T19 is in the suite for the next run. **Correction
(2026-12-12):** the Windows and MSVC smoke steps in this era did not run the
suite at all — see the correction section below.

Two CI-only issues were found and fixed:

- **Windows hybrid toolchain:** Windows CI links with MinGW, while rustup's
  default host is MSVC. The MSVC staticlib failed with `__imp_WaitOnAddress`
  and `__chkstk`; CI now installs `stable-x86_64-pc-windows-gnu`, and the
  link list includes MinGW's `synchronization` import library for
  `WaitOnAddress`/`WakeByAddress*`.
- **Linux extension discovery:** headless `--script` does not scan
  `.gdextension` manifests, and the headless editor aborts on the
  runner. The Linux smoke job writes `demo/.godot/extension_list.cfg` before the
  test, which loads the library deterministically. The Windows jobs later
  needed the same step; see the correction below.

MSVC builds in CI: the Windows matrix still links with MinGW, and a dedicated
`build-msvc` job compiles with the Visual Studio toolchain (`use_mingw=no`,
run `48243993915`). Its test step did not actually run the suite until the
correction below.

### Packaging/web/atomic follow-up (2026-12-06)

- `scripts/package_addon.ps1` filters `[libraries]` to the files actually
  staged, drops import libraries/linker debris, and ships
  `THIRD_PARTY_NOTICES.md`. The Store requires every listed shared library to
  be present.
- Web is built with `threads=no`; the manifest uses `.nothreads` keys to match
  Godot's default single-threaded web export. CI run `47678945657` passed the
  full matrix including the new web leg and the Windows hybrid GNU-Rust link.
- `save_world()` writes a sibling `.tmp` and renames it over the target;
  T12 now also checks overwriting an existing save.
- Far-visual instances disable shadows/GI and maintain a per-archetype
  `custom_aabb` covering the current band.

One more real bug surfaced during the first test run: Godot's `PackedByteArray::resize()` returns an `Error` code (0 on success), **not** the new size. Both the serializer and the loader compared the return value to the requested length, so saves were full of zero bytes and loads failed with `ERR_OUT_OF_MEMORY`. The code now checks `resize(...) != OK`; the byte-equality test then passed.

After the `SConstruct` profile-isolation change, both profiles were rebuilt and re-ran the full T1–T18 suite with 0 failures. Switching profiles now shows `godot-cpp ... is up to date` and recompiles only the three `src/*.cpp` files. Both profiles were rerun on T1–T19 after the save-format and far-band changes, with 0 failures.

`SConstruct` now clones the godot-cpp environment before applying `BUBBLE_LOD_ACTIVE_PROFILE` and the Rust link flags. Previously the define was appended to the shared environment, so alternating `simulation_profile` values invalidated every godot-cpp object signature and triggered a full ~935-file rebuild. The clone confines profile changes to `src/*.cpp` and the final link.

### Release packaging (2026-12-09)

- `release.yml` built only `template_release`, so the first packaged zip could
  not load in the Godot editor (the stock editor is a debug-features build and
  resolves `.template_debug` keys). The workflow now builds **both**
  `template_debug` and `template_release` per platform (run `48244505403`).
- That run's zip is 3.04 MB and contains exactly 10 manifest entries
  (debug + release × Windows x86_64, Linux x86_64, macOS-universal,
  Android arm64, Web wasm32 `.nothreads`); every listed path exists, no
  `.a/.lib/.exp/.pdb` debris, and `SHA256SUMS.txt` matches the zip.
- Installing the zip into a fresh project and running a probe with Godot
  4.7.2 registered `BubbleLODManager` (225 bound methods) and `debug_stats()`
  returned a valid empty snapshot. Headless `--script` needed a seeded
  `.godot/extension_list.cfg`, as on Linux.
- Tag `v0.1.0` (commit `e64681f`) re-ran the workflow (`48252437737`) and
  published the GitHub Release with `bubble_lod-addon.zip` (3,185,673 bytes,
  SHA-256 `dbafb987…cd912`) and `SHA256SUMS.txt`; the downloaded assets match,
  and the zip again has ten manifest entries and only `addons/` at the root.
- Tag `v0.1.1` (commit `61fd468`, run `48263469793`) repackaged the addon with
  the user-facing README and the install/performance docs: 18 files,
  3,187,449 bytes, SHA-256 `25f92bfd…722568`, ten manifest entries. The packaged
  README contains no build/CI sections and no screenshot embeds, and a
  fresh-project probe on Godot 4.7.2 passed against the downloaded zip.


## How the API was checked

godot-cpp's generated headers were produced from the checked-in 4.3 API description:

```shell
python -c "import sys; sys.path.insert(0, 'godot-cpp'); from binding_generator import generate_bindings; generate_bindings(api_filepath='godot-cpp/gdextension/extension_api-4-3.json', interface_filepath='godot-cpp/gdextension/gdextension_interface.json', use_template_get_node=True, bits='64', precision='single', output_dir='godot-cpp', hooks_path='')"
```

1903 generated files (935 class headers). Every symbol used by `src/` was checked against the generated headers, including `PackedScene::instantiate`, `Node3D` transforms/top-level, `Node::reparent`, `ObjectDB::get_instance`, `Callable::bind`, `callable_mp`, `ClassDB::bind_method`, `ADD_PROPERTY`/`ADD_SIGNAL`, `MethodInfo`/`PropertyInfo`, `PROPERTY_HINT_NODE_TYPE`, `memnew`/`memdelete`, `ERR_PRINT`, `ERR_UNAVAILABLE`, `Basis::rotated`, and the `_ready`/`_physics_process`/`_notification` virtual rules.

Two details confirmed explicitly:

- `Wrapped::_notification(int)` is non-virtual, so `BubbleLODManager::_notification` correctly omits `override`.
- `Error` is a valid bound return type (`VARIANT_ENUM_CAST(Error)` is pulled in by the binder).

## Findings and disposition

### 1. Dangling raw node pointers in the archetype pool — FIXED

`ArchetypeRuntime::pool` held `Node3D *`. A parked node freed externally (for example a script deleting `PoolRoot` children) left a dangling pointer that `acquire_node()` would later dereference.

Fix: the pool now stores `ObjectID`. `acquire_node()` resolves each ID through `ObjectDB::get_instance()`, discards stale entries, and skips nodes queued for deletion. `release_node()` and `register_archetype()` push IDs.

### 2. Watchdog callback exposed to GDScript — FIXED

`_on_node_tree_exiting` was registered with `ClassDB::bind_method`, making a private callback callable from scripts. `callable_mp` captures the member pointer directly and does not need the registration.

Fix: removed the `bind_method` call; the method is now private to C++.

### 3. Index-only watchdog connection could corrupt recycled slots — FIXED

The `tree_exiting` Callable was bound only to the slot index. A stale or late connection could mark a new entity in a recycled slot as `UNSYNCED`. The watchdog maps were also not cleared in every defensive path.

Fix: the Callable now binds `(index, generation)`, validates the generation before acting, and uses `CONNECT_ONE_SHOT`. `pull_active_positions()` and `despawn()` clear `watchdog_by_index_` on their null-node paths.

Known constraint (documented): gameplay must not reparent active nodes. Leaving the tree is treated as external deletion; the old node survives under its new parent while the slot becomes `UNSYNCED`.

### 4. Reentrant `run_tick()` from synchronous signals — FIXED

A handler connected to `entity_activated` / `entity_deactivated` / `pool_exhausted` could call `debug_force_tick()`, recursively clearing the scratch vectors the outer tick was iterating.

Fix: `ticking_` guard at the top of `run_tick()`; the activation loop also re-checks each candidate's state, because a synchronous handler may despawn a slot after the candidate list was built.

### 5. Activation replaced the whole basis — FIXED (delta yaw)

The old code built a fresh yaw × scale basis, discarding pitch/roll and sampling the node's current scale.

Fix: the slot's yaw is applied as a delta on the node's current basis (`Basis::rotated(Vector3::UP, delta)`), preserving pitch/roll and scale. `docs/architecture.md` was updated. Note that pooled nodes are not reset to their archetype-authored basis; gameplay-driven pitch/roll/scale changes persist on the node.

## Additional observations (not blockers)

- `SimState` uses `float` planes even in a `precision=double` build; positions narrow to float. Documented in `docs/architecture.md`.
- `debug_force_tick()` bypasses `pull_active_positions()` and does not clamp `delta`; documented in `docs/api.md`.
- No `-Werror`/`/WX` flags, so warnings are not fatal.
- `godot-cpp/gen` is regenerated locally and is not committed.

## CI smoke-leg correction (2026-12-12)

While building an install test, the Windows and MSVC smoke legs were found to be
green without running any test. In run `48279095480` the Windows smoke job
(`148227697813`) and the MSVC job (`148216562486`) both printed

```
SCRIPT ERROR: Parse Error: Identifier "BubbleLODManager" not declared in the current scope.
ERROR: Failed to load script "res://test/run_tests.gd" with error "Parse error".
```

and both concluded `success`. Cause: those jobs never wrote
`demo/.godot/extension_list.cfg`, so Godot could not load the extension;
`run_tests.gd` then failed to parse, and the job only checked the process exit
code. (The plain `win64.exe` is a GUI binary, so PowerShell also leaves
`$LASTEXITCODE` null.) The Linux legs were real and remained real.

Fix (`688ab50`, `b821777`):

- Windows and MSVC register `res://bin/bubble_lod.gdextension` before running.
- All four smoke legs fail unless the captured output contains `TESTS PASS`.
- Windows runs `Godot_v4.7.2-stable_win64_console.exe` so the exit code and
  output are observable.
- `install-test.yml` + `scripts/fresh_install_probe.gd` load the **published**
  zip in a brand-new project on clean Ubuntu and Windows runners.

Verified after the fix: CI run `48975256114` on `b821777` is green and all four
smoke legs print `TESTS PASS (0 failures)` with zero parse errors. Install test
run `48975278677` passed on both runners against `v0.1.1`:
`[install-test] PASS: BubbleLODManager registered; debug_stats() returned 9 keys`.

## Godot 4.6/4.8-stable range check (2026-12-12)

4.6-stable (2026-01-26) and 4.8-stable (2026-12-10) were checked with the
published v0.1.1 zip, superseding the RC 2 line in the M3 section above:

- **4.6-stable** (Windows editor): the zip's library registers
  (`BubbleLODManager`; `debug_stats()` returned 9 keys), the install probe
  passes, and the full T1–T19 suite reports `TESTS PASS (0 failures)` with
  exit 0. The locally built 4.7 library also passes on 4.6 with the demo
  project unmodified (its `config/features` still says 4.7); that run's DLL
  hash is `6f272d5d…805e`, versus `82e9ffb4…e499` for the DLL shipped in the
  zip, so both the shipped and the locally built binaries were exercised.
- **4.8-stable** (Windows editor): the zip's library registers, the install
  probe passes, and the full T1–T19 suite reports `TESTS PASS (0 failures)`.
- **CI run `48994555468`** replaced the RC 2 leg with 4.8-stable and added a
  4.6-stable leg. Both download the Linux `cpp` artifact, register the
  extension, and report `TESTS PASS (0 failures)`, alongside the Ubuntu,
  Windows and MSVC legs (five in total).
