# Non-publishing release workflow run `50807394930` (2026-12-21)

This record documents the non-publishing `release.yml` validation run on merged
`main` and the Windows-only runtime checks performed against its actual
workflow-built addon ZIP. It also records the package documentation link defect
found in that artifact and the local packaging fix validation.

## Workflow identity and result

- **Run ID:** `50807394930`
- **Workflow:** `Release` (`.github/workflows/release.yml`)
- **Event / branch / commit:** `workflow_dispatch` on `main` at
  `f4b42ce1a45d21735d1e0568360313a07e762f8e`
- **URL:** https://github.com/sadi21863-bit/BubbleLOD/actions/runs/50807394930
- **Created:** `2026-12-21T13:07:27Z`
- **Completed:** `2026-12-21T13:36:40Z`
- **Result:** completed / success (all 6 jobs)
- **Publishing step:** `Attach the addon to the GitHub Release` was **skipped**
  because the run was a branch dispatch without a `v*` tag.
- **Publication check:** no new tag or GitHub Release was created; the latest
  releases remained `v0.1.1` and `v0.1.0`.

## All-platform builds — workflow-verified

All five matrix rows built both `template_debug` and `template_release` with
`precision=single`, `simulation_profile=cpp`, and (for Web) `threads=no`.

| Job / target | Toolchain recorded in logs | Debug output | Release output | Artifact ID | Job result |
|---|---|---|---|---|---:|---|
| Linux x86_64 | Ubuntu 22.04 native toolchain | `libbubble_lod.linux.template_debug.x86_64.so` (1,471,896 B) | `libbubble_lod.linux.template_release.x86_64.so` (1,368,464 B) | `17440852205` | success |
| Windows x86_64 | MinGW-w64 12.2.0 (`x86_64-w64-mingw32`) | `bubble_lod.windows.template_debug.x86_64.dll` (1,253,888 B) | `bubble_lod.windows.template_release.x86_64.dll` (1,157,632 B) | `17443185439` | success |
| macOS universal | macOS runner Clang/Xcode toolchain | `libbubble_lod.macos.template_debug.dylib` (843,928 B) | `libbubble_lod.macos.template_release.dylib` (810,744 B) | `17439404653` | success |
| Android arm64 | Android NDK r28b | `libbubble_lod.android.template_debug.arm64.so` (997,576 B) | `libbubble_lod.android.template_release.arm64.so` (917,072 B) | `17440497119` | success |
| Web wasm32 | Emscripten SDK 3.1.62, `threads=no` | `libbubble_lod.web.template_debug.wasm32.nothreads.wasm` (1,138,970 B) | `libbubble_lod.web.template_release.wasm32.nothreads.wasm` (1,113,218 B) | `17441195456` | success |

Logs confirmed SCons linked and installed both configurations for every target.
No build steps failed or were skipped; no step was tolerated via
`continue-on-error`. The only warnings observed were routine runner/Node.js
deprecation and environment warnings.

## Package artifact — workflow-verified and locally verified

- **Artifact:** `bubble_lod-addon`
- **Artifact ID:** `17441059345`
- **File:** `bubble_lod-addon.zip`
- **Size:** `3,724,612` bytes (3.55 MiB, below the 1 GiB limit)
- **ZIP SHA-256:**
  `644897b21c067eef7087676a26e433677737245687d47b165c22f5c848bfaa0a`
- **`SHA256SUMS.txt`:** matches the ZIP hash exactly.
- **Layout:** rooted at `addons/bubble_lod/`.
- **Unwanted build files:** none (`.a`, `.lib`, `.exp`, `.pdb` all excluded).
- **Required documentation present:** `README.md`, `LICENSE.md`,
  `THIRD_PARTY_NOTICES.md`, `docs/api.md`, `docs/architecture.md`,
  `docs/install.md`, `docs/performance.md`, `docs/quickstart.md`.

### Exact ten manifest entries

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

## Windows checks — locally verified against the workflow-built ZIP

### Fresh-install probe (editor/debug library)

- **ZIP SHA-256:** `644897b21c067eef7087676a26e433677737245687d47b165c22f5c848bfaa0a`
- **Extracted debug DLL:**
  `addons/bubble_lod/windows/bubble_lod.windows.template_debug.x86_64.dll`
  - Size: 1,253,888 bytes
  - SHA-256: `52300ae7641ab00e01067e7962c6ad05e1d04c27dee4aae92081608e134c023d`
- **Runtime:** Godot 4.7.2-stable official console binary (SHA-256
  `c8f0a6bc45a19b33541501e57f6f7cd972ab18453743266339d495cbbe846643`)
- **Result:** exit code 0, empty stderr, stdout:
  `[install-test] PASS: BubbleLODManager registered; debug_stats() returned 9 keys`
- **Scope:** this validates the Windows editor/debug library loading in a fresh
  temporary project. It does not exercise spawning, ticking, rendering,
  save/load or other platforms.

### Exported-release probe (headless class/API smoke)

- **Extracted release DLL:**
  `addons/bubble_lod/windows/bubble_lod.windows.template_release.x86_64.dll`
  - Size: 1,157,632 bytes
  - SHA-256: `31277fcc16c352bfe7d11cdbac1dc66a2dfad5ea036ce9a0ff1c61a4ee71e491`
- **Export:** Godot 4.7.2-stable Windows Desktop `export-release` (x86_64,
  embedded PCK, standard release template).
- **Exported executable:** `BubbleLODExportProbe.exe`, 109,272,856 bytes,
  SHA-256 `0d7d78c54823ef4cc73847e2bd8e6ba6c26b937e924f08df88a54196d47db7fb`
- **Exported sidecar release DLL hash:** matched `31277fcc…71e491`.
- **Result:** exported executable run with `--headless` exited 0, empty stderr:
  `[export-test] PASS: BubbleLODManager registered; debug_stats keys=9; stage_profile keys=37`
- **Scope:** this is a headless exported-release load/API smoke test. It checks
  Dictionary size (`37`) for `get_stage_profile()` but does not verify each key
  name/value, profiling-enabled behavior, spawning, ticking, activation,
  rendering, far-band visuals, or save/load. The 37-key suite assertions are in
  the separate headless runtime logs, not in this export probe.

## Documentation link defect in the original artifact

The workflow-built package itself passed build, manifest, binary-presence and
checksum checks, but its shipped Markdown failed local link validation:

- **Original workflow ZIP:** 14 broken relative links across 8 shipped Markdown
  files:
  - 4 in `README.md` pointing to repository-only benchmark/evidence reports
  - 9 in `docs/performance.md` pointing to repository-only benchmark reports,
    evidence directories, the benchmark script and the development plan
  - 1 in `docs/architecture.md` pointing to `../plan/bubble_lod_plan_v2.md`
- This record does **not** treat the original workflow ZIP as a clean package
  candidate for publication. The documentation was corrected and
  `scripts/package_addon.ps1` now runs
  `scripts/validate_addon_markdown_links.py` before creating the ZIP, failing on
  any missing supported inline local Markdown link/image target.
- **Local corrected-candidate check:** the updated docs + validator + the same
  workflow-built binaries were repackaged in a temporary workspace. The
  validator passed (`20` local links across `8` Markdown files); the candidate
  ZIP had 19 entries, the same ten manifest entries/binaries, no unwanted build
  files, and its extracted binaries matched the workflow artifact hashes.
- **Still required:** a fresh non-publishing `release.yml` workflow run after
  this documentation/packaging change is merged, to produce and validate the
  final workflow-generated package.

## Follow-up review fixes (2026-12-21, local only)

Independent review of the local candidate found one packaging cleanup defect
and one CI coverage gap; both were fixed locally without changing production
code or rebuilding any library:

- **Stale-ZIP defect and correction:** previously the validator ran before the
  old target ZIP was removed, so a failed validation could leave a previous
  `dist/bubble_lod-addon.zip` in place. `scripts/package_addon.ps1` now computes
  the target path first, removes only that exact previous platform ZIP (and
  suffix-matching ZIP) before validation, validates Markdown, compresses to a
  temporary ZIP beside the target, moves it into place only after successful
  compression, and removes temporary/final output in its error path.
- **Packaging regression scenarios (real PowerShell script in temporary
  workspaces; command:
  `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\\package_addon.ps1 -Platform all -OutputDir dist`):**
  - Case A, stale final ZIP + broken Markdown: exit **1**, prior final ZIP
    removed, no replacement ZIP or temporary ZIP left, error named
    `missing-case-a.md`; an unrelated `bubble_lod-addon-windows.zip` remained
    untouched.
  - Case B, no prior ZIP + broken Markdown: exit **1**, no ZIP created and no
    temporary ZIP left, error named `missing-case-b.md`.
  - Case C, existing ZIP + valid Markdown: exit **0**, prior ZIP replaced by a
    new 3,593,604-byte ZIP that opens cleanly (`zipfile.testzip()` returned
    `None`), no temporary ZIP left.
  - Case D, simulated compression failure (temporary test double that wrote a
    partial temporary ZIP then threw): exit **1**, no final ZIP and no
    temporary ZIP left; simulated error surfaced.
  - Case E, no prior ZIP + valid Markdown: exit **0**, final ZIP produced
    (3,593,604 bytes, SHA-256
    `ab183071d48b2243210fb7cbb4e96a0835b7dbfd2ae559b76e061b91effaf848` for
    that run), 19 entries, 10 manifest entries, all 10 library hashes matched
    the original workflow artifacts listed above, no unwanted file extensions,
    README truncation marker absent, and all 20 local Markdown links across 8
    files validated. Archive SHA-256 varies between rebuilds because ZIP
    entry timestamps differ; binary contents and manifest are identical.
- **Validator follow-up:** fixed escaped `\\[...]` false positives, rejected
  Windows drive-letter absolute paths instead of treating them as URI schemes,
  and made target lookup case-sensitive by comparing exact staged relative
  paths. Validator fixture tests increased from 6 to **11** and all 11 passed
  (`python scripts/test_validate_addon_markdown_links.py -v`). The original
  workflow ZIP still fails with the same 14 broken links; the corrected local
  candidate validates cleanly. Known unsupported subset remains: reference-style
  links, raw HTML links/images, and fragment/heading existence checks.
- **CI integration:** fixture tests now run in `.github/workflows/ci.yml` via a
  lightweight `markdown-link-validator` job (workflow triggers: `workflow_call`,
  `push`, `pull_request`, `merge_group`) and in `.github/workflows/release.yml`
  in the `package` job after `setup-python` and before packaging. These new
  workflow steps have not yet run on GitHub and no new workflow run is claimed.
- **Documentation corrections:** clarified setter/getter profiling wording,
  validator scope/fragment limitation in `docs/publishing.md`, C++ versus
  hybrid Godot-version coverage in `README.md`, and three-trial/Windows-host
  qualification for clean-tick benchmark summaries.
- **Local-vs-fresh distinction unchanged:** the corrected candidate is still a
  local reconstruction using the original workflow-built binaries; no fresh
  workflow-generated package exists yet, and no new tag or release exists.

## Publication safety — verified

- No tags were created.
- No GitHub Releases were created or modified; existing releases remain
  `v0.1.1` and `v0.1.0`.
- The workflow's tag-only publishing step was skipped.
- No repository file, commit, branch, PR, secret or setting was changed by the
  workflow dispatch.

## Remaining release gates (not satisfied by this run)

- Linux, macOS, Android and Web runtime/export testing (this run proves
  compilation and packaging only).
- Hybrid release runtime testing (not built by `release.yml`).
- Final all-platform package artifact generated by a fresh workflow run after
  these documentation and validator changes are merged.
- Published-release `install-test.yml` dispatch after an actual release exists.
- Final version decision, curated release notes, README/Asset Store listing
  review, tag and publication approval.
