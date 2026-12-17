# Security policy

## Supported versions

The latest release on the `main` branch is supported with security fixes. Older 0.1.x builds may be asked to upgrade.

## Reporting a vulnerability

Please do **not** open a public issue. Use GitHub's private vulnerability reporting:

<https://github.com/sadi21863-bit/BubbleLOD/security/advisories/new>

If that page is unavailable, open a minimal issue that says only "security report — please provide a private channel" without technical details, and the maintainer will follow up.

## Scope

BubbleLOD is a native extension loaded into the Godot process. The parts that touch untrusted input are:

- **Save files.** `load_world()` parses a binary blob with a magic value, a version, a payload size and an FNV-1a checksum. The parser is fuzzed by test T19 and rejects truncated, mutated and oversized inputs; version 2 payload records are decoded and validated as non-null data-only Variants before any state is committed. A malformed file is still the most likely attack surface. Do not load save files from untrusted sources.
- **Archetype scenes.** Pooled nodes come from `PackedScene`s your project registers; the addon does not load files by path.
- **Build scripts.** `scripts/*.ps1` run locally with your user account. They do not download executables.

## What to include

- The BubbleLOD version and the exact Godot version.
- Platform and architecture.
- A minimal save file or scene that triggers the problem, if you can share one privately.
- Whether the issue also reproduces in a debug build and in a release export.

## Disclosure

Please give the maintainer a reasonable window to ship a fix before publishing details.
