# Continuous-focus far-band benchmark summary

Each process runs `benchmark_continuous_focus.gd`: a constant far-band population on a 300-340 m ring with focus moving along a deterministic 20 m circle every tick, so focus changes every tick and Phase 2B-3 intentionally takes the full-rebuild path. Tick timing is measured with profiling disabled; counters come from a separate profiling-enabled window of the same workload. Baseline records derive equivalent counters from the baseline's per-tick `far_entities`/`far_layers` and simulator capacity schedule.

- Records: 24 (invalid/failed validation: 0)
- Godot: 4.7.2-stable (official) build=official
- OS: Windows 10.0.19045 (Windows)
- CPU: AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G logical_cpus=2
- Display driver: headless host=LAPTOP-5US7QL1L UTC=2026-12-19T18:28:22
- Labels: baseline-c8aa082-release, current-d99f0ce-release
- Build configurations: [('template_release', 'cpp', 'godot-4.7.2-stable-editor-console')]

## Tick time (normal path, profiling disabled)

| Count | Archetype | Label | Trials | Samples | Mean ms | p50 ms | p95 ms | p99 ms | Min/Max ms | Per-trial mean range | Per-trial p99 range |
|---:|---|---|---:|---:|---:|---:|---:|---:|---|---|---|
| 10000 | multi | baseline-c8aa082-release | 3 | 600 | 2.717 | 2.607 | 3.227 | 3.701 | 2.543/16.153 | 2.632-2.835 | 2.983-3.738 |
| 10000 | multi | current-d99f0ce-release | 3 | 600 | 2.806 | 2.700 | 3.414 | 3.897 | 2.593/9.239 | 2.800-2.810 | 3.644-3.899 |
| 10000 | single | baseline-c8aa082-release | 3 | 600 | 1.367 | 1.325 | 1.532 | 2.051 | 1.268/3.415 | 1.349-1.380 | 1.954-2.233 |
| 10000 | single | current-d99f0ce-release | 3 | 600 | 1.434 | 1.406 | 1.575 | 1.762 | 1.340/2.331 | 1.421-1.448 | 1.565-2.000 |
| 50000 | multi | baseline-c8aa082-release | 3 | 600 | 13.201 | 13.038 | 14.080 | 15.513 | 12.675/24.950 | 13.107-13.293 | 15.294-15.682 |
| 50000 | multi | current-d99f0ce-release | 3 | 600 | 13.809 | 13.607 | 15.343 | 16.559 | 13.046/19.702 | 13.655-13.940 | 16.014-17.099 |
| 50000 | single | baseline-c8aa082-release | 3 | 600 | 6.892 | 6.756 | 7.523 | 8.729 | 6.548/16.730 | 6.843-6.920 | 8.116-10.025 |
| 50000 | single | current-d99f0ce-release | 3 | 600 | 7.437 | 7.285 | 8.192 | 9.695 | 7.035/19.386 | 7.405-7.483 | 9.162-10.650 |

## Far-band work counters (profiling pass, per tick average)

| Count | Archetype | Label | Counter ticks | Full rebuilds | Clean | Slots scanned | Dirty entities | Transform writes | Uploads | Upload bytes | AABB updates | Visibility changes | Far layers | Source |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10000 | multi | baseline-c8aa082-release | 360 | 360 | 0 | 16,384 | 10,000 | 20,000 | 2.000 | 1,572,864 | 2.000 | n/a | 2.000 | derived_baseline_profile |
| 10000 | multi | current-d99f0ce-release | 360 | 360 | 0 | 16,384 | 10,000 | 20,000 | 2.000 | 1,572,864 | 2.000 | 0.000 | 2.000 | measured |
| 10000 | single | baseline-c8aa082-release | 360 | 360 | 0 | 16,384 | 10,000 | 10,000 | 1.000 | 786,432 | 1.000 | n/a | 1.000 | derived_baseline_profile |
| 10000 | single | current-d99f0ce-release | 360 | 360 | 0 | 16,384 | 10,000 | 10,000 | 1.000 | 786,432 | 1.000 | 0.000 | 1.000 | measured |
| 50000 | multi | baseline-c8aa082-release | 360 | 360 | 0 | 65,536 | 50,000 | 100,000 | 2.000 | 6,291,456 | 2.000 | n/a | 2.000 | derived_baseline_profile |
| 50000 | multi | current-d99f0ce-release | 360 | 360 | 0 | 65,536 | 50,000 | 100,000 | 2.000 | 6,291,456 | 2.000 | 0.000 | 2.000 | measured |
| 50000 | single | baseline-c8aa082-release | 360 | 360 | 0 | 65,536 | 50,000 | 50,000 | 1.000 | 3,145,728 | 1.000 | n/a | 1.000 | derived_baseline_profile |
| 50000 | single | current-d99f0ce-release | 360 | 360 | 0 | 65,536 | 50,000 | 50,000 | 1.000 | 3,145,728 | 1.000 | 0.000 | 1.000 | measured |
