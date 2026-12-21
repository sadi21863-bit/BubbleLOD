# Release continuous-focus benchmark build configuration

Both labels were compiled with the exact `template_release` C++ flags emitted by this repository's
Scons build for the current toolchain (`python -m SCons -n verbose=yes target=template_release
precision=single simulation_profile=cpp`):

```text
g++ -o <obj> -c -std=c++17 -fno-exceptions -Wwrite-strings -fvisibility=hidden -O3 \
  -DWINDOWS_ENABLED -DTHREADS_ENABLED -DNDEBUG -DGDEXTENSION \
  -Igodot-cpp\include -Igodot-cpp\gen\include -Isrc <source>.cpp
```

`DEBUG_ENABLED` and `DEV_ENABLED` are **not** defined. The release link command was:

```text
g++ -Wl,--no-undefined -static -static-libgcc -static-libstdc++ -fvisibility=hidden -s -shared \
  -o <extension>.dll <baseline/current objects> <release godot-cpp support archive> \
  -Wl,--out-implib,<implib>.a
```

Compiler/toolchain: MinGW-w64 GCC 16.2.0 (`x86_64-ucrt-posix-seh`), Windows x86_64.

## Support-library closure

The repository's prebuilt `godot-cpp` static library was built for `template_debug`. A full
940-object `template_release` rebuild of every unused godot-cpp class was not practical on the
2-logical-CPU host, so the needed dependency closure was compiled from the exact SCons
`template_release` compile commands instead:

1. A probe link of the release extension objects against the debug archive was mapped with GNU ld
   `-Wl,-Map`; 63 archive members were pulled by the linker.
2. The corresponding 64 source files (including both `godot-cpp/src/core/object.cpp` and
   `godot-cpp/gen/src/classes/object.cpp`, which share a basename in the archive) were compiled
   with the exact release flags above. Two sources (`char_string.cpp`, `error_macros.cpp`) include
   `<string>`/`<cstdio>`, which are not present in this stripped local MinGW header set; they were
   compiled with minimal include shims (an empty `<string>` header, since that translation unit uses
   no `std::` symbol, and `<cstdio>` forwarding to `<stdio.h>`). Neither shim changes code/behavior.
3. The 64 release objects were archived with `ar rcs` into a minimal release support archive.
   Both baseline and current extensions linked against that same archive with `--no-undefined`; no
   debug-compiled godot-cpp object is linked into either extension DLL.

This is a release-configured extension plus release-configured dependency closure, not a claim
that every unused godot-cpp class was compiled. The SHA-256 table below identifies the retained source DLL artifacts. **The benchmark records the source DLL identity, but does not independently establish the hash of the DLL loaded from the staged project directory for every run.** Per-run staged hashes/logs were not retained; see `review-cleanup-notes.md`.

## Binary identities

| Label | Commit | Source objects | SHA-256 |
|---|---|---|---|
| baseline | `c8aa0826827a6fdc396fd67de6fca91bcdcbdb8b` | `c8aa082` `bubble_lod_manager.cpp/.h` + unchanged `register_types.cpp`, `sim_state.cpp`, `gen/doc_data.gen.cpp` | `9ec5cc4a0f2eccd4a2d8a4ba715874e54b1f4130d74c124cf7c84bb01784ed2a` |
| current | `d99f0ceaf879d54645a6c28d1d65c0c94d6b609d` | `d99f0ce` `bubble_lod_manager.cpp/.h` + unchanged other sources | `4d8073e950a897f0f06d826a83543fada7f5dd61884b4792602e924924c4204f` |

Runtime engine executable (identical for both labels): Godot 4.7.2-stable official console binary,
SHA-256 `c8f0a6bc45a19b33541501e57f6f7cd972ab18453743266339d495cbbe846643` (verify against the
value in `run-manifest.json`). It is the same official editor console runtime used by the original
debug benchmark, so the comparison isolates the extension build configuration. The Windows release
export-template executable is compiled with path overrides disabled and does not accept `--path` or
a positional `project.godot`, so it was not used.

## Debug-only assertion verification

- Release preprocessing (`g++ -E -P` with release flags) contains 2 occurrences of
  `validate_far_membership_invariant` (header declaration + function definition) and 0 occurrences
  of `DEV_ASSERT failed`; debug preprocessing contains 4 occurrences of
  `validate_far_membership_invariant` (adding the call/assertion) and 33 of `DEV_ASSERT failed`.
- The release extension DLL contains 0 occurrences of the `DEV_ASSERT failed`/`FATAL: DEV_ASSERT`
  strings; the debug DLL contains 12 of each. The release binaries therefore do not execute the
  debug-only membership validator, which is consistent with `DEV_ASSERT` being compiled only under
  `DEBUG_ENABLED`.
- Author-reported release-DLL check: The author reports that the release DLL passed 249/249 checks (`TESTS PASS`) when loaded by the editor console runtime. The raw log for that specific run was not retained in the committed evidence, so this claim is not independently reproducible from the archived artifacts. The separate `final-verification/` logs do not replace it.

Exact diagnostics: `assertion-evidence.txt`.
