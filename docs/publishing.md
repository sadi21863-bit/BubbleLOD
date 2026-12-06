# Publishing BubbleLOD

## Version and compatibility

- Engine compatibility floor: **4.6** (`demo/bin/bubble_lod.gdextension`).
- godot-cpp branch: **4.3** API description, built against Godot **4.7.2-stable** locally.
- License: MIT (see `LICENSE.md`).

Bump the version in `rust/Cargo.toml` only when the Rust ABI changes; `sim_core_version()` is the runtime probe and must match the C++ `_ready()` check.

## Release checklist

1. **Clean build + tests, both profiles**

   ```powershell
   .\scripts\build_and_test.ps1 -Godot <path-to-godot-4.7>
   python -m SCons target=template_debug precision=single simulation_profile=hybrid
   cargo test --release --manifest-path rust/Cargo.toml
   godot --path demo --headless --script res://test/run_tests.gd
   ```

2. **Class reference is embedded.** Open the project once with `godot --headless --editor --quit`; the generated `src/gen/doc_data.gen.cpp` must compile (the SCons build fails if the XML is malformed).

3. **Release libraries.** Use the CI `make_build.yml` workflow (or local template-release builds) to produce `template_release` libraries for Windows, Linux, macOS, Android, and Web. The stock editor only loads `template_debug` + `single`; exported games load the release libraries.

4. **Package the addon zip**

   ```powershell
   .\scripts\package_addon.ps1 -Platform all
   ```

   Inspect `dist/bubble_lod-addon.zip`: it must contain `addons/bubble_lod/bubble_lod.gdextension`, the per-platform directories, `LICENSE.md`, `README.md`, and `docs/`.

5. **Smoke-test the zip in a fresh project.** Copy `addons/bubble_lod` into a new Godot project, open it, and confirm `BubbleLODManager` appears in the Create Node dialog and in the editor help.

6. **Tag and publish.** Push the tag, attach the zip to a GitHub Release, and submit the same zip to the Godot Asset Library (MIT, compatibility 4.6–4.7, icon/screenshots). Keep the `cpp` profile as the default; mention the optional `simulation_profile=hybrid` build in the description.

## CI status

`ci.yml` builds `cpp` for Linux, Windows, macOS-universal, Android-arm64, and Web, plus native `cpp`/`hybrid` legs for Linux and Windows, then runs headless T1–T18 on Ubuntu and Windows. `make_build.yml` is the manual all-platform packaging workflow.

The full matrix passed on GitHub Actions on 2026-12-06 (run 47636506038): seven build legs and both smoke tests green. Windows CI uses MinGW, not MSVC; the MSVC build path is still unverified. Linux smoke writes `.godot/extension_list.cfg` before running because headless `--script` does not scan GDExtension manifests there.
