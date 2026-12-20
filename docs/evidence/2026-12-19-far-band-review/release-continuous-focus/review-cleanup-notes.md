# Review-cleanup provenance and interpretation notes (2026-12-20)

This addendum was added during the D1-D11 documentation/evidence cleanup. It does not alter
the original raw logs, `run-manifest.json`, `trials.json`, or `summary.json`/`summary.md`.

## Staged DLL identity limitation (D4)

`run-manifest.json` records the retained source DLL paths and their SHA-256 values, and the
benchmark script receives `--binary-sha256` as a command-line label. The staging procedure copied
the selected source DLL over the project's debug library path before each process and restored the
original debug DLL afterward. Per-run staged-file hashes, file timestamps, or immutable staging
snapshots were not retained, and the raw JSON lines do not independently inspect the loaded DLL.

**The benchmark records the source DLL identity, but does not independently establish the hash of the DLL loaded from the staged project directory for every run.** Baseline/current behavioral
fingerprints (workload counters, API behavior, assertion-string absence) are supporting evidence,
not definitive binary identity proof. The retained source artifacts in the author's temporary
workspace still match the manifest hashes, but that does not prove which bytes were staged for
each individual trial.

## Missing raw release-DLL test log (D5)

**The author reports that the release DLL passed 249/249 checks. The raw log for that specific run was not retained in the committed evidence, so this claim is not independently reproducible from the archived artifacts.** The 19 logs under `final-verification/` are separate configuration test
logs, not a raw log of the release-DLL-specific run. No retrospective log was fabricated or
inserted.

## 10k multi statistical interpretation (D7)

The raw measured means are preserved unchanged (10k multi baseline 2.717 ms, current 2.806 ms, delta +0.089 ms / +3.28%). The three baseline trial means are 2.835, 2.684, 2.632 ms; the three current trial means are 2.808, 2.810, 2.800 ms. Those ranges overlap and the current trial means lie inside the baseline trial range.

The measured means are higher in all four cells. However, the 10k multi trial means overlap, so its +3.28% difference is not distinguishable from run-to-run variation with only three process-level trials. The other three cells show consistently higher current-build measurements in this experiment. These findings are limited to one host and should not be treated as a general hardware performance guarantee. Specifically, this is one constrained 2-logical-CPU laptop host; the other three measured cells show 10k single +4.91%, 50k single +7.91%, and 50k multi +4.61%. No statistical significance is claimed; any t-test or similar comparison would be exploratory/descriptive only with n=3 trials per label.

## Debug validator attribution (D6)

The debug-only invariant validator may contribute to the larger debug-build overhead. Its individual contribution was not isolated; compiler optimization and dependency-build differences also distinguish the debug and release configurations. Specifically, debug builds used `-O2 -DDEBUG_ENABLED`, release builds used `-O3 -DNDEBUG`, and the godot-cpp dependency closures were compiled separately.

## Final-verification provenance (D8)

See `../final-verification/PROVENANCE.md`. The final-verification logs lack embedded commit and
binary hashes; source-parity outputs contain `"commit":"unknown"`. Exact test-binary/commit
identity is therefore not independently established by those retained log contents.
