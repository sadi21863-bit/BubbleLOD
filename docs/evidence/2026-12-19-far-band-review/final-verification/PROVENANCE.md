# Final-verification log provenance (review-cleanup addition, 2026-12-20)

**Provenance limitation:** The 19 logs in this directory were preserved unchanged from the author's local post-change verification runs. They contain no embedded commit or extension-binary hash metadata; the three `source-parity-*.txt` logs contain `"commit":"unknown"` in their `[verify-json]` lines.

Author-supplied context (not independently reconstructible from the retained log contents alone):

- Engine: Godot 4.7.2-stable official console binary, headless (the logs include the engine version
  header; parity logs include the engine version JSON).
- Intended source context at execution: the working tree based on `d99f0ce` with the subsequent
  test-script BOM removal (`963bf4f` content) and benchmark/documentation working-tree edits; no
  C++ implementation source changed between `d99f0ce` and the cleanup pass.
- Commands (by log group, all run from the repository root with `--path demo`):
  - `tests-godot-4.7.2-cpp.txt`, `tests-godot-4.7.2-hybrid.txt`, `tests-godot-4.6-cpp.txt`,
    `tests-godot-4.8-cpp.txt`: Godot 4.7.2/4.6/4.8 console, `--headless --script res://test/run_tests.gd`
  - `determinism-cpp.txt`, `determinism-hybrid.txt`: Godot 4.7.2 console, `--headless --script res://test/determinism.gd`
  - `dirty-parity-*.txt`: Godot 4.7.2/4.6/4.8 console, `--rendering-method <backend> --resolution 1280x720 --audio-driver Dummy --script res://test/far_dirty_parity.gd`
  - `proxy-parity-*.txt`: same rendering flags with `--script res://test/far_proxy_parity.gd`
  - `source-parity-*.txt`: same rendering flags with `--script res://test/rendered_benchmark.gd -- --verify-only`
- Local extension DLLs used for those runs were the author's debug/cpp and debug/hybrid builds from
  the same source tree; exact binary hashes were not written into the logs and are not claimed as
  independently established here.

No historical log line was modified to insert retrospective metadata. These logs remain
author-generated supporting evidence; their exact binary/commit identity cannot be independently
established from the retained log contents alone.
