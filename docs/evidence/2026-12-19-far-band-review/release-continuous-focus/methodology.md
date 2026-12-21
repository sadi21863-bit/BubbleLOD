# Release continuous-focus benchmark methodology

## Comparison and build

- Baseline: `c8aa0826827a6fdc396fd67de6fca91bcdcbdb8b`.
- Current: `d99f0ceaf879d54645a6c28d1d65c0c94d6b609d`.
- Both extension DLLs were compiled with `template_release` flags (`-O3`, `-DNDEBUG`, no
  `DEBUG_ENABLED`, no `DEV_ENABLED`) and linked against the same release-configured godot-cpp
  dependency closure. See `build-config.md` for exact flags, support archive construction, engine
  SHA-256 and binary hashes.
- Runtime engine: Godot 4.7.2-stable official editor console binary, headless, identical for both
  labels and identical to the earlier debug benchmark (`docs/evidence/2026-12-19-far-band-review/
  continuous-focus/`). The release export-template executable could not run the project because it
  is compiled without path-override support; test-only execution was therefore kept on the same
  editor runtime, while the extension binary under test is the template_release build.
- Author-reported release-DLL check (raw log not retained): The author reports that the release DLL passed 249/249 checks. The raw log for that specific run was not retained in the committed evidence, so this claim is not independently reproducible from the archived artifacts. The 19 logs under `../final-verification/` are separate configuration test logs, not a release-DLL-specific raw log.

## Workload (unchanged from the debug benchmark)

- Constant far population on a ring around the origin: radius `300 + 5 * (i % 9)` m (300-340 m),
  angle `TAU * i / count`, y=0, rotation 0; all entities remain frozen outside `activate_radius`
  (150 m) and inside `far_visual_radius` (450 m).
- Focus moves along a deterministic 20 m circle every tick:
  `focus(step) = (cos(step*0.017)*20, 0, sin(step*0.017)*20)`. Focus changes every tick, so
  Phase 2B-3 intentionally invalidates and takes the full-rebuild fallback every tick.
- Matrix: counts 10,000 and 50,000; archetypes single (`Wanderer.tscn`) and multi
  (`FarVisualCases.make_multi_mesh_scene()`); 3 independent fresh-process trials per cell.
- Each process: 20 warm-up ticks (includes first MultiMesh/layer creation and buffer growth),
  200 measured ticks with stage profiling disabled, and a separate 120-tick profiling-enabled
  counter window continuing at the same focus trajectory.
- Tick timing: `Time.get_ticks_usec()` immediately around `debug_force_tick(1/30)`, with focus set
  before the timer; measured tick samples are stored per trial in `trials.json` and raw logs.
  Percentiles use nearest-rank (`ceil(p/100*n)-1`) per trial and on the combined 600 samples per
  cell; per-trial ranges are in `summary.md`/`summary.json`.
- Counters: profiling-enabled window; full rebuild count is ticks with `slots_scanned > 0`;
  clean/incremental from the same per-tick profiles. Baseline `c8aa082` predates detailed
  counters, so its slots/dirty/transform/upload/bytes/AABB totals are derived from per-tick
  `far_entities`, `far_layers`, and the SimState capacity schedule (identical derivation in every
  trial); current detailed measured totals matched derived expectations exactly. Baseline
  visibility counters do not exist and are reported as n/a; current measured
  `visibility_writes=0`, `visibility_changes=0` over the counter window (layers already visible).

## Machine / environment

From trial JSON (`summary.json`): Windows 10.0.19045, AMD A9-9420 RADEON R5 5 Compute Cores
2C+3G, 2 logical CPUs, headless display driver, host LAPTOP-5US7QL1L, 24 records, 0 invalid.
This is a single constrained laptop host (2 logical cores); results are not a broad hardware
claim.

## Execution order and isolation

One fresh process per trial, sequential; no other local benchmark/build processes were active.
Order alternated per config:

- Trial 1: baseline, current
- Trial 2: current, baseline
- Trial 3: baseline, current

Actual sequential command lines, start/end UTC timestamps, process exit codes, process wall times,
DLL SHA-256 values and raw-log paths are recorded in `run-manifest.json`. All 24 matrix processes
exited 0 and reported `status=ok` with `validation.ok=true`.

**Staged-binary identity limitation:** the manifest records retained source DLL paths/hashes, and the raw JSON `build.binary_sha256` value is a command-line label. Per-run staged DLL hashes, staging snapshots, or staging logs were not retained. **The benchmark records the source DLL identity, but does not independently establish the hash of the DLL loaded from the staged project directory for every run.** Baseline/current behavioral fingerprints are supporting evidence, not definitive binary identity proof. See `review-cleanup-notes.md` for the full disclosure.

Discarded/failed matrix runs: none. A preliminary 1000-entity smoke run used to validate the
updated JSON fields was not part of the timing matrix. The release export-template runtime was
tested and rejected command-line project paths (disabled at engine compile time); no timings were
taken from it.

## Result comparison against the earlier debug measurements

Old debug results (`docs/evidence/2026-12-19-far-band-review/continuous-focus/summary.md`) were
collected with `template_debug` extension builds (`-O2 -DDEBUG_ENABLED`) and the same editor
runtime. Measured mean deltas are smaller in all four cells than the earlier debug-build
measurements:

| Cell | Debug baseline/current mean ms (delta) | Release baseline/current mean ms (delta) |
|---|---:|---:|
| 10k single | 1.490 / 1.750 (+17.45%) | 1.367 / 1.434 (+4.91%, +0.067 ms) |
| 10k multi | 3.004 / 3.262 (+8.56%) | 2.717 / 2.806 (+3.28%, +0.089 ms) |
| 50k single | 7.675 / 8.846 (+15.26%) | 6.892 / 7.437 (+7.91%, +0.545 ms) |
| 50k multi | 14.549 / 16.030 (+10.18%) | 13.201 / 13.809 (+4.61%, +0.608 ms) |

The measured means are higher in all four cells. However, the 10k multi trial means overlap, so its +3.28% difference is not distinguishable from run-to-run variation with only three process-level trials. The other three cells show consistently higher current-build measurements in this experiment. These findings are limited to one host and should not be treated as a general hardware performance guarantee.

Release cell deltas are +4.91% / +3.28% / +7.91% / +4.61% (+0.067 to +0.608 ms). The 10k multi baseline trial means are 2.835, 2.684, 2.632 ms and current trial means are 2.808, 2.810, 2.800 ms; the current trial means fall inside the baseline range. Findings are limited to one constrained 2-logical-CPU laptop host. No statistical significance is claimed; any t-test comparison would be exploratory/descriptive only at n=3 trials per label.

The debug-only invariant validator may contribute to the larger debug-build overhead. Its individual contribution was not isolated; compiler optimization and dependency-build differences also distinguish the debug and release configurations. The validator's absence in both release binaries is verified (see `assertion-evidence.txt`), but its causal share of the debug delta was not measured; debug builds used `-O2 -DDEBUG_ENABLED`, release builds used `-O3 -DNDEBUG`, and the godot-cpp dependency closures were compiled separately. The remaining measured release difference is reported as a known continuous-focus limitation, without changing focus-invalidation architecture.

All per-trial aggregate statistics and per-tick counters are in `summary.md` and `summary.json`;
combined per-trial records and raw logs are in `trials.json` and `raw/`.
