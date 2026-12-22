# Windows fresh-install preflight (2026-12-21)

Local Windows-only preflight of the addon packaging and fresh-install path for
Phase 2B-3. This is not the final all-platform release artifact check; the
published-release install test remains to be run against the actual release zip.

## Provenance

- **Execution date:** 2026-12-21
- **Base commit:** `f4b42ce1a45d21735d1e0568360313a07e762f8e` (`main` merge of PR #6)
- **Workspace state:** `main` plus pending release-readiness documentation updates
- **Packaging command:** `scripts/package_addon.ps1 -Platform windows -OutputDir dist` in a temporary copy of the repository files
- **Packaged zip:** `bubble_lod-addon-windows.zip`
  - Size: 941,850 bytes
  - SHA-256: `e25d9d67e54dd0cdec2b670e2ee5df1fb2d6005e627033ae306ce39b28cf37e6`
  - Manifest filtering: kept 2 Windows library entries (debug + release), dropped 58 unbuilt entries
- **Archive entries:**
  - `addons/bubble_lod/bubble_lod.gdextension`
  - `addons/bubble_lod/LICENSE.md`
  - `addons/bubble_lod/README.md`
  - `addons/bubble_lod/THIRD_PARTY_NOTICES.md`
  - `addons/bubble_lod/docs/api.md`
  - `addons/bubble_lod/docs/architecture.md`
  - `addons/bubble_lod/docs/install.md`
  - `addons/bubble_lod/docs/performance.md`
  - `addons/bubble_lod/docs/quickstart.md`
  - `addons/bubble_lod/windows/bubble_lod.windows.template_debug.x86_64.dll`
  - `addons/bubble_lod/windows/bubble_lod.windows.template_release.x86_64.dll`
- **Probe project:** extracted zip into a new temporary project, added minimal `project.godot` and `.godot/extension_list.cfg`, copied `scripts/fresh_install_probe.gd` to `probe.gd`
- **Godot runtime:** Godot 4.7.2-stable official console binary
  `Godot_v4.7.2-stable_win64_console.exe`
  - SHA-256: `c8f0a6bc45a19b33541501e57f6f7cd972ab18453743266339d495cbbe846643`
- **Command:** `Godot_v4.7.2-stable_win64_console.exe --path <probe> --headless --script res://probe.gd`

## Result

- **Exit code:** 0
- **Output:** `[install-test] PASS: BubbleLODManager registered; debug_stats() returned 9 keys`
- **Stdout log:** `probe.stdout.txt`
  - SHA-256: `4cd2fab10bf16804a7f48dd69e2e74a0f443a1402d53e90f4a82c221ddec91de`
- **Stderr log:** `probe.stderr.txt` (empty)
  - SHA-256: `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`

## Scope limitation

This validates Windows packaging and fresh-project loading using the local
Windows debug/release libraries. It does not validate Linux, macOS, Android, or
Web artifacts, exported-game runtime loading, or the published all-platform
release zip. Those remain part of final release verification.
