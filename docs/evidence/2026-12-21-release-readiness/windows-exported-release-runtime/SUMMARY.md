# Windows exported-release runtime probe (2026-12-21)

Local Windows x86_64 check that the packaged addon's release library loads and
works from a Godot-exported release build, not only from the editor console.

## Provenance

- **Execution date:** 2026-12-21
- **Base commit:** `f4b42ce1a45d21735d1e0568360313a07e762f8e` (`main` merge of PR #6)
- **Workspace state:** `main` plus pending release-readiness documentation updates
- **Source addon zip:** temporary Windows-only zip built from the workspace
  - SHA-256: `e25d9d67e54dd0cdec2b670e2ee5df1fb2d6005e627033ae306ce39b28cf37e6`
  - Contains both debug and release Windows x86_64 libraries and updated docs
- **Export engine:** Godot 4.7.2-stable official console binary
  `Godot_v4.7.2-stable_win64_console.exe`
  - SHA-256: `c8f0a6bc45a19b33541501e57f6f7cd972ab18453743266339d495cbbe846643`
- **Export template:** installed `4.7.2.stable` Windows release x86_64 template
- **Export preset:** Windows Desktop, `export_filter="all_resources"`,
  `include_filter=""`, `binary_format/embed_pck=true`, x86_64
- **Export command:** `Godot_v4.7.2-stable_win64_console.exe --headless --path <temp-probe> --export-release "Windows Desktop" <build>/BubbleLODExportProbe.exe`
- **Probe project:** new temporary project containing the extracted addon, a
  minimal `main.tscn`, and a script that instantiates `BubbleLODManager`, calls
  `debug_stats()`, and calls `get_stage_profile()`.

## Result

- **Export exit code:** 0; stderr empty
- **Exported files:**
  - `BubbleLODExportProbe.exe` — 109,272,152 bytes, SHA-256
    `6f4397940d1a5be5bf1401e27262c35c28f5b41ff200e31cd5ce42ca2d431a29`
  - `bubble_lod.windows.template_release.x86_64.dll` — 1,137,152 bytes,
    SHA-256
    `4d8073e950a897f0f06d826a83543fada7f5dd61884b4792602e924924c4204f`
    (matches the retained release DLL tested in `../windows-release-runtime/`)
- **Exported game run command:** `BubbleLODExportProbe.exe --headless`
- **Run exit code:** 0; stderr empty
- **Run output:**
  `[export-test] PASS: BubbleLODManager registered; debug_stats keys=9; stage_profile keys=37`
- **Logs:**
  - `export.stdout.txt` — SHA-256
    `22bd77506ea934ddf6076faed28c349371544c857ae94bff95ee5aeec7a42ee4`
  - `export.stderr.txt` — empty
  - `run.stdout.txt` — SHA-256
    `16bb10dac78c3883285063e52e8f1bea336f11c089d2607afc24a4a9333c7851`
  - `run.stderr.txt` — empty

## Scope limitation

This verifies the Windows x86_64 C++ profile from an exported release build
only. It does not provide runtime evidence for Linux, macOS, Android, Web, or
the hybrid profile, and it is not the final all-platform release artifact.
