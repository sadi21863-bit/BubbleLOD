# Changelog

All notable changes to BubbleLOD are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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

[0.1.0]: https://github.com/sadi21863-bit/BubbleLOD/releases/tag/v0.1.0
[0.1.1]: https://github.com/sadi21863-bit/BubbleLOD/releases/tag/v0.1.1
