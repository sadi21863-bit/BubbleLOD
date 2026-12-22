# BubbleLOD v0.2.0 release candidate evidence (2026-12-22)

This record documents the fresh non-publishing `release.yml` run on merged
`main`, direct inspection of its generated package artifact, and the
Windows-only runtime checks performed against that exact candidate artifact.
No tag, GitHub Release or publication was created.

## Workflow identity and result

- **Workflow run:** `51117300946` (attempt 1)
- **Workflow:** `Release` (`.github/workflows/release.yml`)
- **Event / ref / commit:** `workflow_dispatch` on `main` at
  `9a712fd9492d00fc2413548365f546e967198bcb`
- **URL:** https://github.com/sadi21863-bit/BubbleLOD/actions/runs/51117300946
- **Created / completed:** `2026-12-22T17:02:01Z` -> `2026-12-22T17:37:22Z`
- **Result:** completed / **success** (all 6 jobs; metadata in
  `workflow-run.json`)
- **Build jobs (all success):** Linux x86_64, Windows x86_64, macOS universal,
  Android arm64 and Web wasm32 each built both `template_debug` and
  `template_release` with `precision=single`, `simulation_profile=cpp`, and
  `threads=no` for Web.
- **Package job:** success (17 steps); `Test packaged Markdown link validator`,
  `Package the addon`, `Check the zip contents and size` and
  `Upload the packaged addon` all succeeded.
- **Publishing step:** `Attach the addon to the GitHub Release` was **skipped**
  (step 14) because this was not a tag run.
- **Publication check:** no tag or GitHub Release was created; the latest
  releases remain `v0.1.1` and `v0.1.0`, and no new tag exists.

Workflow artifacts (`workflow-artifacts.json`):

| Artifact | Artifact ID | Size (bytes) |
| --- | ---: | ---: |
| `bubble_lod-addon` | `17575392053` | 3,699,094 |
| `bubble_lod-release-windows` | `17575737618` | 894,222 |
| `bubble_lod-release-web` | `17572168456` | 503,533 |
| `bubble_lod-release-linux` | `17572083567` | 1,004,645 |
| `bubble_lod-release-macos` | `17570323932` | 619,470 |
| `bubble_lod-release-android` | `17570024912` | 623,092 |

## Fresh package artifact - inspected

- **Artifact:** `bubble_lod-addon` (`bubble_lod-addon.zip` and `SHA256SUMS.txt`)
- **ZIP size:** `3,725,486` bytes (3.55 MiB, below the 1 GiB Asset Store limit)
- **ZIP SHA-256:**
  `6b5e1e2f1a35c4f5c7a6726463d0cc3a4116f56abedee22ed8d47fa934b9c993`
- **`SHA256SUMS.txt`:** exact match to the ZIP SHA-256
- **ZIP integrity:** `zipfile.testzip()` returned `None`; 19 file entries,
  all under `addons/bubble_lod/`, forward-slash paths, no directory or
  duplicate entries, no unwanted `.a`/`.lib`/`.exp`/`.pdb`/`.tmp`/`.log` files
- **Shipped Markdown files:** 8 (`README.md`, `LICENSE.md`,
  `THIRD_PARTY_NOTICES.md`, and `docs/{api,architecture,install,performance,quickstart}.md`)
- **README truncation:** marker `<!-- addon-readme-end -->` absent; no
  `## Screenshots`, `## Building` or `## Repository layout` headings present;
  13,440 bytes / 145 lines
- **Packaged Markdown validation:** exit 0, stdout
  `OK: validated 20 local Markdown link(s) across 8 Markdown file(s).`, empty
  stderr (`validator.stdout.txt`, `validator.stderr.txt`)

Full entry listing, manifest and hash tables:
`addon-zip-entries.txt`, `addon-manifest.gdextension`, `addon-libraries.txt`,
`platform-artifact-hashes.txt`, `artifact-verification.json`,
`readme-check.txt`.

### Filtered manifest (10 entries)

```text
macos.single.debug = "./macos/libbubble_lod.macos.template_debug.dylib"
macos.single.release = "./macos/libbubble_lod.macos.template_release.dylib"
windows.x86_64.single.debug = "./windows/bubble_lod.windows.template_debug.x86_64.dll"
windows.x86_64.single.release = "./windows/bubble_lod.windows.template_release.x86_64.dll"
linux.x86_64.single.debug = "./linux/libbubble_lod.linux.template_debug.x86_64.so"
linux.x86_64.single.release = "./linux/libbubble_lod.linux.template_release.x86_64.so"
android.arm64.single.debug = "./android/libbubble_lod.android.template_debug.arm64.so"
android.arm64.single.release = "./android/libbubble_lod.android.template_release.arm64.so"
web.wasm32.single.debug = "./web/libbubble_lod.web.template_debug.wasm32.nothreads.wasm"
web.wasm32.single.release = "./web/libbubble_lod.web.template_release.wasm32.nothreads.wasm"
```

### Ten shipped libraries - hashes and provenance

All 10 ZIP libraries match the corresponding build-job artifact files by
SHA-256 (`10/10`).

| Manifest key | Size (bytes) | SHA-256 |
| --- | ---: | --- |
| `macos.single.debug` | 843,928 | `f75ac76ea3d3e016e739a15f7670e9e3b20f251a28b30d66e1b47a11b2c56be6` |
| `macos.single.release` | 810,744 | `4894cba9f3c38e80166e6f403866c26e717211af51d12e7420073c7cb13b4e2e` |
| `windows.x86_64.single.debug` | 1,253,888 | `d29c361e6ffe59d851905d36b7123f61140a5c6fdc962bb73fee97e8315e4ceb` |
| `windows.x86_64.single.release` | 1,157,632 | `01fc3fff25dcc23114cf1f256a96f7ec023d3a992760061097fae75a02fc4ed7` |
| `linux.x86_64.single.debug` | 1,471,896 | `9023e734249846f96343d1531c5f145b8e9e4fb41aacb46e9e52aef5bceedf85` |
| `linux.x86_64.single.release` | 1,368,464 | `6adb0a8d470a9f94c3fe3dc678c7e25f4247f1d4ff3970e4d0b939b84090ac68` |
| `android.arm64.single.debug` | 997,576 | `c159397052901e7490a60df35b09ab4bdb5ddb2748940bd05218ff382b7bffc5` |
| `android.arm64.single.release` | 917,072 | `2140b735cf7efa363500788add78e121b19dab6a892d2631a027bfb099b135e4` |
| `web.wasm32.single.debug` | 1,138,970 | `331afa0c6b49d3946a8b3c01bedb01df107c7c65622c51875611dae8bf85f315` |
| `web.wasm32.single.release` | 1,113,218 | `76e8d24b7f3a6a999140070e594551a662c2aad904d24601cfab2e7471ff20ef` |

## Windows x86_64 runtime checks - locally verified against this artifact

All three checks used the extracted fresh candidate ZIP and official Godot
**4.7.2-stable** console binary
`Godot_v4.7.2-stable_win64_console.exe`
(SHA-256 `c8f0a6bc45a19b33541501e57f6f7cd972ab18453743266339d495cbbe846643`,
version `4.7.2.stable.official.ed1daf0bf`).

### Fresh-install probe (artifact debug DLL)

- Extracted artifact debug DLL:
  `addons/bubble_lod/windows/bubble_lod.windows.template_debug.x86_64.dll`
  (SHA-256 `d29c361e6ffe59d851905d36b7123f61140a5c6fdc962bb73fee97e8315e4ceb`)
- Brand-new temporary project; only the extracted `addons/bubble_lod`, a
  minimal `project.godot`, a seeded `.godot/extension_list.cfg` (headless
  `--script` does not scan manifests) and `scripts/fresh_install_probe.gd`
- Command: `Godot_v4.7.2-stable_win64_console.exe --path <probe-project> --headless --script res://probe.gd`
- **Exit 0; empty stderr; stdout:**
  `[install-test] PASS: BubbleLODManager registered; debug_stats() returned 9 keys`
- Logs: `windows-fresh-install/probe.stdout.txt` (SHA-256
  `082f99050eddebbe60f237a28ba05e33bab676c74d7aa24ca976731f65c99f1f`),
  `probe.stderr.txt` (empty).

### 249-check suite against the exact artifact release DLL

- Extracted artifact release DLL:
  `addons/bubble_lod/windows/bubble_lod.windows.template_release.x86_64.dll`
  (SHA-256 `01fc3fff25dcc23114cf1f256a96f7ec023d3a992760061097fae75a02fc4ed7`)
- An isolated copy of `demo/` was staged; the artifact release DLL was copied
  to both lightweight manifest paths
  (`bubble_lod.windows.template_debug.x86_64.dll` and
  `bubble_lod.windows.template_release.x86_64.dll`) so the editor-console
  runtime loads the release-configured binary; both staged hashes were
  verified to equal `01fc3fff...4ed7`.
- Command: `Godot_v4.7.2-stable_win64_console.exe --headless --path <staged-demo> --script res://test/run_tests.gd`
- **Exit 0; 249 `[PASS]`, 0 `[FAIL]`; final line `TESTS PASS (0 failures)`**
- Logs: `windows-release-runtime/run-tests-release.stdout.txt` (SHA-256
  `570d46c173d11f99c17918afadde8f9db7b64e0050686656d1f898fa2faaa663`),
  `run-tests-release.stderr.txt` (25,155 bytes of expected negative-path
  engine diagnostics; SHA-256
  `d21fd684dcfec0be340d49470d2d7c2e76c3ea9a98f17e0428c23d31067e3d60`).

### Exported-release probe (artifact release DLL)

- New temporary project with the extracted `addons/bubble_lod`, a minimal
  scene/script and a Windows Desktop export preset (`embed_pck=true`,
  `x86_64`).
- Export command: `Godot_v4.7.2-stable_win64_console.exe --headless --path <probe-project> --export-release "Windows Desktop" <build>/BubbleLODReleaseProbe.exe`
- Export output (exit 0, empty stderr): `BubbleLODReleaseProbe.exe`
  (109,272,864 bytes; SHA-256
  `da99933b8b06c0316ea862f45f1470b4868e74b09a0dbe19a8893cea0bd3030e`) and
  sidecar `bubble_lod.windows.template_release.x86_64.dll` (SHA-256
  `01fc3fff25dcc23114cf1f256a96f7ec023d3a992760061097fae75a02fc4ed7`,
  identical to the artifact release DLL).
- Run command: `BubbleLODReleaseProbe.exe --headless`
- **Exit 0; empty stderr; stdout:**
  `[export-test] PASS: BubbleLODManager registered; debug_stats keys=9; stage_profile keys=37`
- Logs: `windows-exported-release/{export,run}.{stdout,stderr}.txt`,
  metadata/hashes in `metadata.txt`.

## Scope limitations - explicitly not verified

- This is a **Windows x86_64 `cpp`-profile** verification only. The candidate's
  Linux, macOS, Android and Web libraries were built, packaged and hash-checked
  but **were not run** in exported projects or on target devices/browsers.
- The optional Rust **hybrid release** profile was not runtime-tested.
- The fresh-install probe is a mechanical headless project test, **not** a human
  install on an untouched machine (tracked in issue #1).
- macOS real-hardware load/Gatekeeper testing (issue #4), Android arm64/Web
  exported-project runtime testing (issue #2), and community benchmarks
  (issue #5) remain open.
- The exported-release probe checks class registration and `debug_stats()`/
  `get_stage_profile()` Dictionary sizes (9 and 37); full behavioral assertions
  are in the 249-check suite above, not in that probe.
- The separate push CI run `51108659380` on the same code commit
  `9a712fd` passed 14/15 jobs; its unaffected macOS debug build job was
  cancelled by GitHub hosted-runner capacity before runner assignment
  (`runner_id: 0`, 0 steps) on attempts 1-3. No code, compiler or test failure
  was reported; the release workflow run above built macOS debug and release
  successfully on runner `1000004174`.

## Publication safety and next gates

- No tag, GitHub Release, publication, PR, or repository change was created by
  this validation run. The release-publish step was skipped.
- The candidate was built from `9a712fd`, which includes the bounded F3
  nested-image Markdown validator fix and 14 validator fixture tests.
- Remaining release gates: human fresh install (#1), Android and Web exported
  runtime (#2), macOS real-hardware load (#4), Linux runtime, hybrid release
  runtime, finalization of version/changelog/curated notes/store listing, and
  **explicit owner authorization** for tag creation and publication.
- After an authorized tag run, replace the generated GitHub Release body with
  the curated notes (see `docs/release-notes-v0.2.0.md`) and dispatch
  `install-test.yml` against the published `v0.2.0` release. The tagged run will
  produce a fresh artifact; use its attached `SHA256SUMS.txt` for the final
  published hash.
