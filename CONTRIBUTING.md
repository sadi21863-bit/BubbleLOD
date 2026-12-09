# Contributing to BubbleLOD

Thanks for taking the time to help. This project is a GDExtension with a small surface: a manager node, a fixed tick, pooled nodes near the focus and flat arrays outside. Changes that keep that surface small are easier to review.

## Before you start

- **Bugs and small fixes:** open a pull request directly. Include the platform, Godot version and what you ran.
- **New API or behaviour changes:** open an issue first (or a discussion) so the shape can be agreed before the code. The public API is documented in [`docs/api.md`](docs/api.md); changing it needs a doc update in the same pull request.
- **2D support is out of scope.** The manager is built on `Node3D`.

## Build

Initialize the bindings submodule once:

```shell
git submodule update --init --recursive godot-cpp
```

Then build the profile you are changing:

```shell
python -m SCons target=template_debug precision=single
python -m SCons target=template_debug precision=single simulation_profile=hybrid
```

MinGW-w64 instead of MSVC: put its `bin/` on `PATH` and add `use_mingw=yes`. The Rust core has its own tests:

```shell
cargo test --release --manifest-path rust/Cargo.toml
```

## Test

The headless suite is the gate. It must stay at zero failures:

```shell
godot --path demo --headless --script res://test/run_tests.gd
```

If you touched the tick or the Rust core, also run the determinism check against both builds; the hashes must match:

```shell
godot --path demo --headless --script res://test/determinism.gd
```

If you touched performance-sensitive code, run the benchmark before and after and say so in the pull request:

```shell
godot --path demo --headless --script res://test/benchmark.gd
```

## Style

- Match the surrounding C++ and GDScript. The repository has a `.clang-format`, but CI does not enforce formatting yet.
- Keep the public API, the embedded class reference (`doc_classes/BubbleLODManager.xml`) and `docs/api.md` in sync.
- No new dependencies unless there is no reasonable alternative.
- Update `docs/` and `CHANGELOG.md` when a change is user-visible.

## Pull requests

- One topic per pull request.
- Describe what changed, why, and what you tested (commands and platforms).
- CI must be green. The Windows matrix uses MinGW; a separate job builds and tests with MSVC.
- By contributing you agree that your changes are licensed under the MIT license in [`LICENSE.md`](LICENSE.md).

## Reporting security issues

Do not open a public issue for a security problem. See [`SECURITY.md`](SECURITY.md).
