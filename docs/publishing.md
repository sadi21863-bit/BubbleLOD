# Publishing BubbleLOD

## Version and compatibility

- Engine compatibility floor: **4.6** (`demo/bin/bubble_lod.gdextension`).
- godot-cpp API baseline: **4.3**, intentionally conservative; the extension only uses 4.3-era APIs and the same library passes on Godot 4.6, 4.7.2 and 4.8-stable. Raise it only when adopting a newer API.
- Godot **4.6-stable** (2026-01-26) and **4.8-stable** (2026-12-10) both pass the T1–T19 suite with the shipped v0.1.1 libraries; dedicated CI smoke legs cover the floor and the latest release.
- The merged Phase 2B-3 lifecycle, far-band fast-path/dirty-tracking, far-visual, proxy and profiler hardening passes **T1-T28** (**249 checks, 0 failures**) in retained local logs under Godot **4.6-stable**, **4.7.2-stable** (cpp and hybrid) and **4.8-stable** (Windows x86_64, MinGW-w64 `template_debug` build; see provenance limitations in `docs/evidence/2026-12-19-far-band-review/final-verification/PROVENANCE.md`); the separate windowed proxy parity check passes 7/7 cases with zero differing pixels on Forward+, Mobile and Compatibility, and the unchanged source parity check passes 4/4 on all three backends. The post-merge CI run `50789081534` passed all 14 jobs, and a Windows x86_64 release-configured rerun on 2026-12-21 passed 249/249 with retained logs in `docs/evidence/2026-12-21-release-readiness/windows-release-runtime/`. Reports: [`benchmark-baseline-2026-12-18.md`](benchmark-baseline-2026-12-18.md), [`far-visual-proxies-2026-12-19.md`](far-visual-proxies-2026-12-19.md), [`far-band-dirty-tracking-2026-12-19.md`](far-band-dirty-tracking-2026-12-19.md).
- License: MIT (see `LICENSE.md`). The addon zip also includes `THIRD_PARTY_NOTICES.md` for godot-cpp.
- Latest published release: **v0.1.1** (2026-12-09), a packaging and documentation update of v0.1.0 - see `CHANGELOG.md` and the GitHub Release for the packaged zip and `SHA256SUMS.txt`.
- Prepared release candidate: **v0.2.0** (2026-12-22; not yet tagged or published). Non-publishing `release.yml` run `51117300946` on `main` at `9a712fd` built both variants for all five platforms and produced the ten-library zip (3,725,486 bytes, SHA-256 `6b5e1e2f1a35c4f5c7a6726463d0cc3a4116f56abedee22ed8d47fa934b9c993`); see `docs/release-notes-v0.2.0.md` and `docs/evidence/2026-12-22-release-candidate/SUMMARY.md`.

Bump the version in `rust/Cargo.toml` only when the Rust ABI changes; `sim_core_version()` is the runtime probe and must match the C++ `_ready()` check.

## Release checklist

1. **Clean build + tests, both profiles**

   ```powershell
   .\scripts\build_and_test.ps1 -Godot <path-to-godot-4.7>
   python -m SCons target=template_debug precision=single simulation_profile=hybrid
   cargo test --release --manifest-path rust/Cargo.toml
   godot --path demo --headless --script res://test/run_tests.gd
   ```

2. **Class reference is embedded.** The SCons build compiles `doc_classes/BubbleLODManager.xml` through `GodotCPPDocData`; a malformed XML fails the build. Do not rely on a cold `godot --headless --editor --quit` import until Godot PR #123658 lands — the upstream editor-doc callback can crash. Seed `demo/.godot/extension_list.cfg` first if an editor pass is required.

3. **Release libraries.** Use the CI `release.yml` workflow (or local `template_release` builds) for every platform you intend to ship. A usable zip needs **both** variants: the stock editor only loads `template_debug` + `single`, while exported games load `template_release`. `release.yml` builds both per platform for that reason.

4. **Web is single-threaded.** Godot's default web export is single-threaded and uses the `nothreads` feature tag. Build the web library with `threads=no`; the manifest points at `*.wasm32.nothreads.wasm`. A threaded web export would need a separate binary and separate manifest keys.

5. **Package the addon zip**

   ```powershell
   .\scripts\package_addon.ps1 -Platform all
   ```

   The script copies only platform directories that exist and rewrites the manifest to contain only libraries actually present in the zip. This is required by the Asset Store: every shared library listed in `.gdextension` must be present. Build every variant you advertise before packaging; the repo manifest may list more platforms than a given build.

   The packaged README is cut at the `<!-- addon-readme-end -->` marker in the repository README, and its Screenshots section is removed; keep user-facing documentation above that marker. Before writing the zip, `package_addon.ps1` runs `scripts/validate_addon_markdown_links.py` over every staged Markdown file and fails if a supported inline local Markdown link or image target is missing from the package. The validator checks inline Markdown links and image references only: it ignores fenced/inline code, external URLs, mailto links and standalone anchors; it does not parse reference-style Markdown links or raw HTML links/images; and it checks local target-file existence only, without validating fragment/heading anchors. Its fixture tests run with `python scripts/test_validate_addon_markdown_links.py` and execute in CI.

6. **Smoke-test the zip in a fresh project.** Copy `addons/bubble_lod` into a new Godot project, open it, and confirm `BubbleLODManager` appears in the Create Node dialog and in the editor help. Check that the packaged manifest contains only the files in the zip, and that the packaged README has no broken relative links.

7. **Tag, review notes, and publish.** Prepare the next version and curated release notes only after the publication gates pass. Pushing a `v*` tag triggers `release.yml`, which builds `template_debug` and `template_release` libraries for Linux x86_64, Windows x86_64, macOS-universal, Android-arm64 and Web (single-threaded), packages one all-platform addon zip, writes `SHA256SUMS.txt`, and attaches both to a GitHub Release. The workflow creates the GitHub Release with `gh release create ... --generate-notes`; tag annotation text is **not** used as the GitHub Release body. After the workflow completes, review the generated notes, then edit the GitHub Release body to include the curated notes and compatibility/migration information before announcing publication. A `workflow_dispatch` run on a branch is build/package validation only and does not attach or publish a release.

   ```powershell
   git tag v0.2.0
   git push origin v0.2.0
   ```

   Release notes must state the supported Godot versions (4.6 floor, 4.7.2 tested, 4.8-stable compatibility) and the known limitations (3D only, no prewarm/fast travel, reserved fields, hybrid source-only). They must also disclose Phase 2B-3's additive 24-key `get_stage_profile()` surface (37 keys total), the non-finite activation and far-membership behavior changes, the supported external layer-node recovery limits, and the measured worst-case continuous-focus slowdown (up to +17.45% debug and +7.91% release on the single tested host). Curated release notes are edited into the GitHub Release body after the workflow creates the release; they are the first thing a downloader reads.

   The packaged manifest is filtered to those five platforms. Add a matrix row to `release.yml` (and the corresponding binary) before advertising another platform in the store listing.

## Asset Store vs Asset Library

The Asset Store is in beta and is the successor to the Asset Library. They do not accept the same artifact.

| Dimension | Asset Store (target) | Legacy Asset Library |
|---|---|---|
| Artifact | Zip upload per version | Repository + commit |
| Layout | `addons/asset_name/` required | `addons/asset_name/` recommended |
| Icon | **16:9 thumbnail** required | Square 1:1, minimum 128×128 |
| Compatibility | Min/max Godot version per upload | One Godot version per entry |
| Size | 1 GB per version | Repository-dependent |
| AI disclosure | Required if AI-assisted | Not part of the form |
| Shared libraries | Every library listed in `.gdextension` must be present | Not explicitly checked |

Store listing also needs: English name/summary/description, license text with copyright, source link, screenshots, and a changelog. The repository includes `assets/thumbnail.png` (1280×720, 16:9) and `assets/icon.png` (512×512) as starting points; regenerate them with `python scripts/generate_brand_assets.py`. A 1280×720 demo screenshot lives at `demo/screenshots/demo-01.png`; recapture it with `godot --path demo --resolution 1280x720 --script res://test/capture.gd` (needs a real window). Keep the `cpp` profile as the default; mention the optional `simulation_profile=hybrid` build in the description. Ready-to-paste listing copy, the AI-disclosure wording, a media checklist and pre-submission checks live in [`docs/asset-store-listing.md`](asset-store-listing.md).

## CI status

`ci.yml` builds `cpp` for Linux, Windows, macOS-universal, Android-arm64, and Web, plus native `cpp`/`hybrid` legs for Linux and Windows, then runs the headless suite (`run_tests.gd`, currently T1-T28 / 249 checks) on Ubuntu and Windows. It also builds the alternative CMake path with CMake 3.17.5 on Linux, runs `determinism.gd` against both Linux `cpp` and `hybrid` artifacts and compares their hashes, and builds/tests MSVC on Windows. `make_build.yml` is the manual all-platform build that uploads per-target artifacts (it does not write a zip); `release.yml` builds and packages the Asset Store zip on a `v*` tag.

The full matrix passed on GitHub Actions (run `48994555468`, v0.1.1 suite T1–T19), including the dedicated **MSVC** build-and-test leg (`use_mingw=no`) and the **4.6-stable**/**4.8-stable** compatibility legs; the other Windows legs use MinGW. The lifecycle hardening commit `9e814bf` (suite T1–T22) also passed the full matrix in run `50088263971` after rerunning the macOS job that the first attempt left queued without a runner. Every smoke leg asserts `TESTS PASS` in the captured output: a GDScript that fails to parse never runs and Godot still exits 0, so the exit code alone is not a test result. Linux smoke writes `.godot/extension_list.cfg` before running because headless `--script` does not scan GDExtension manifests there.

The Phase 1 baseline/profiler commit `f9667d0` (suite T1–T26) passed the full matrix in run `50254080304`, including the new CMake 3.17.5 configure/build job and the `cpp`-vs-`hybrid` determinism hash comparison, after rerunning the macOS job that the first attempt left queued without a hosted runner.

The merged Phase 2B-3 commit `f4b42ce` passed the full post-merge matrix in run `50789081534` (14/14 jobs, including macOS), after the earlier PR run's hosted macOS allocation failure.

The non-publishing release workflow run `50807394930` on `f4b42ce` built both debug and release libraries for all five platforms, packaged and checksummed the addon ZIP, skipped the tag-only GitHub Release step, and was verified with Windows-only fresh-install and exported-release smoke tests. Evidence and scope limitations are recorded in `docs/evidence/2026-12-21-release-readiness/workflow-50807394930/`.

The fresh release-candidate run `51117300946` on `main` at `9a712fd` (2026-12-22) succeeded for all six jobs: five platform builds and the package job produced the ten-library ZIP, ran the packaged Markdown validator (20 local links across 8 files) and skipped the tag-only GitHub Release step. The ZIP had 19 entries, 10 manifest libraries matching the platform build artifacts, and no unwanted build files; Windows x86_64 Godot 4.7.2-stable checks against that exact artifact passed the fresh-install probe, 249/249 checks against its release DLL and an exported-release headless probe. Linux, macOS, Android, Web and hybrid release runtime remain untested. Evidence: `docs/evidence/2026-12-22-release-candidate/SUMMARY.md`.

## Install test

`install-test.yml` is a manual workflow that installs a **published** release in a brand-new project on clean Ubuntu and Windows runners — no build tree, no local cache. It is the mechanical version of "can a stranger install this":

```shell
gh workflow run install-test.yml -f tag=v0.1.1
```

It downloads `bubble_lod-addon.zip` from the release, extracts it into an empty project, seeds `extension_list.cfg` (headless `--script` does not scan for manifests), copies `scripts/fresh_install_probe.gd`, and fails unless the probe prints `[install-test] PASS`. Releases are created with the repository token, so a `release: published` trigger would not start a workflow; dispatch it after each release.

A local Windows-only packaging/fresh-project preflight with Phase 2B-3 sources and the updated packaged docs passed on 2026-12-21 (`docs/evidence/2026-12-21-release-readiness/windows-fresh-install-preflight/`), and an exported Windows release build from the same package loaded the release DLL and verified `get_stage_profile()` returns 37 keys (`docs/evidence/2026-12-21-release-readiness/windows-exported-release-runtime/`). On 2026-12-22 the fresh workflow-generated candidate ZIP was checked on Windows x86_64 with Godot 4.7.2-stable: fresh-install probe PASS, 249/249 checks against the artifact release DLL, and exported-release probe PASS (`docs/evidence/2026-12-22-release-candidate/`). None of these replaces dispatching `install-test.yml` against an actual all-platform published release.

The first dispatch against `v0.1.1` passed on both runners (run `48975278677`): `BubbleLODManager` registered and `debug_stats()` returned 9 keys on Ubuntu and Windows. The Windows legs invoke Godot's console wrapper (`*_console.exe`): PowerShell leaves `$LASTEXITCODE` null after the GUI binary, so an assertion against the plain `win64.exe` cannot observe the result.

## Launch gates that need a human

These are the checks CI cannot make. None of them is claimed as done in the README, the release notes or the store copy:

- [ ] A human install on a machine the repository has never touched, following only [`install.md`](install.md). The mechanical part is covered on clean Ubuntu and Windows runners by the `install-test` workflow (run `48975278677`, `v0.1.1`: both passed). Tracked in #1.
- [ ] macOS: load the downloaded `.dylib` on real Intel and Apple Silicon hardware (Gatekeeper/quarantine). The maintainer has no Mac device; tracked in #4.
- [ ] Android arm64 and Web: run an exported project; CI only builds the libraries. Tracked in #2.
- [ ] Asset Store submission and the live listing URL.
