# Windows release-configured runtime test (2026-12-21)

This directory records a release-configured runtime execution of the merged
Phase 2B-3 extension on Windows x86_64. It closes the previously missing raw
log for the release-DLL 249-check run for that binary identity, while remaining
a single-platform, single-profile runtime check.

## Provenance

- **Execution date:** 2026-12-21
- **Merged commit tested:** `f4b42ce1a45d21735d1e0568360313a07e762f8e`
  (`main` merge of PR #6)
- **Reviewed tree:** `c7234d0dfd3331de0d7082c9177fce45b4054420`
- **Production source identity:** no changes under `src/`, `SConstruct`,
  `CMakeLists.txt`, or `rust/` between `d99f0ceaf879d54645a6c28d1d65c0c94d6b609d`
  and `f4b42ce`; the tested release DLL is the retained artifact built at
  `d99f0ce` with SHA-256 below. Its hash matches the `current-d99f0ce-release`
  entry in
  `docs/evidence/2026-12-19-far-band-review/release-continuous-focus/run-manifest.json`.
- **Extension binary:** `demo/bin/windows/bubble_lod.windows.template_release.x86_64.dll`
  - SHA-256: `4d8073e950a897f0f06d826a83543fada7f5dd61884b4792602e924924c4204f`
  - Build configuration: `template_release`, `precision=single`,
    `simulation_profile=cpp` (MinGW-w64 GCC 16.2.0, `-O3 -DNDEBUG`, no
    `DEBUG_ENABLED`; see
    `docs/evidence/2026-12-19-far-band-review/release-continuous-focus/build-config.md`)
- **Runtime engine:** Godot 4.7.2-stable official console binary
  `Godot_v4.7.2-stable_win64_console.exe`
  - SHA-256: `c8f0a6bc45a19b33541501e57f6f7cd972ab18453743266339d495cbbe846643`
- **Test command:** `Godot_v4.7.2-stable_win64_console.exe --headless --path <temp-demo> --script res://test/run_tests.gd`

## Staging method

The repository `demo/` directory was copied to an isolated temporary directory.
The release DLL above was copied over
`demo/bin/windows/bubble_lod.windows.template_debug.x86_64.dll` in that
temporary copy only, forcing the editor-console runtime to load the
release-configured binary through the debug library key. The staged file's
SHA-256 was verified to match the release DLL hash before execution. The
working repository was not modified by the test.

## Result

- **Exit code:** 0
- **Assertions:** 249 `[PASS]`, 0 `[FAIL]`
- **Final line:** `TESTS PASS (0 failures)`
- **Stdout log:** `run-tests-release.stdout.txt`
  - SHA-256: `518f5c8a2d726c0392808fe5c46103d97d54423b1ee9df66f9082311bbb15c9b`
- **Stderr log:** `run-tests-release.stderr.txt`
  - SHA-256: `0e56c96fa6a5660de4f23ecdd65fd226c8118b6cb9844eb6ccbd754c58e51d3a`

The stderr file contains the test suite's expected negative-path engine error
diagnostics (for example deliberate invalid `spawn()`,
`register_archetype()`, payload, snapshot, and proxy-validation calls). The
assertions all passed and the process exited 0.

## Scope limitation

This verifies the C++ profile on Windows x86_64 with a release-configured
extension binary only. It does not provide runtime evidence for the hybrid
profile, Android, Web, macOS, Linux, or a packaged fresh-install artifact.
