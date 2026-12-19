# Continuous-focus far-band benchmark summary

Each process runs `benchmark_continuous_focus.gd`: a constant far-band population on a 300-340 m ring with focus moving along a deterministic 20 m circle every tick, so focus changes every tick and Phase 2B-3 intentionally takes the full-rebuild path. Tick timing is measured with profiling disabled; counters come from a separate profiling-enabled window of the same workload. Baseline records derive equivalent counters from the baseline's per-tick `far_entities`/`far_layers` and simulator capacity schedule.

- Records: 24 (invalid/failed validation: 0)
- Godot: 4.7.2-stable (official) build=official
- OS: Windows 10.0.19045 (Windows)
- CPU: AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G logical_cpus=2
- Display driver: headless host=LAPTOP-5US7QL1L UTC=2026-12-19T17:11:19
- Labels: baseline-c8aa082, current-6a3df4f

## Tick time (normal path, profiling disabled)

| Count | Archetype | Label | Trials | Samples | Mean ms | p50 ms | p95 ms | p99 ms | Min/Max ms | Per-trial mean range | Per-trial p99 range |
|---:|---|---|---:|---:|---:|---:|---:|---:|---|---|---|
| 10000 | multi | baseline-c8aa082 | 3 | 600 | 3.004 | 2.903 | 3.216 | 3.730 | 2.828/30.120 | 2.956-3.088 | 3.621-3.763 |
| 10000 | multi | current-6a3df4f | 3 | 600 | 3.262 | 3.167 | 3.675 | 4.305 | 3.082/7.506 | 3.246-3.292 | 4.053-4.305 |
| 10000 | single | baseline-c8aa082 | 3 | 600 | 1.490 | 1.456 | 1.630 | 1.744 | 1.417/3.117 | 1.459-1.535 | 1.700-1.874 |
| 10000 | single | current-6a3df4f | 3 | 600 | 1.750 | 1.692 | 1.949 | 2.457 | 1.612/3.374 | 1.721-1.782 | 2.138-2.565 |
| 50000 | multi | baseline-c8aa082 | 3 | 600 | 14.549 | 14.402 | 15.540 | 16.685 | 14.064/20.543 | 14.428-14.659 | 16.447-17.057 |
| 50000 | multi | current-6a3df4f | 3 | 600 | 16.030 | 15.865 | 17.098 | 18.208 | 15.465/21.929 | 16.009-16.048 | 18.052-18.453 |
| 50000 | single | baseline-c8aa082 | 3 | 600 | 7.675 | 7.484 | 8.354 | 10.047 | 7.272/25.483 | 7.576-7.739 | 9.400-13.772 |
| 50000 | single | current-6a3df4f | 3 | 600 | 8.846 | 8.731 | 9.539 | 10.579 | 8.398/11.247 | 8.822-8.863 | 10.219-10.684 |

## Far-band work counters (profiling pass, per tick average)

| Count | Archetype | Label | Counter ticks | Full rebuilds | Clean | Slots scanned | Dirty entities | Transform writes | Uploads | Upload bytes | AABB updates | Far layers | Source |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10000 | multi | baseline-c8aa082 | 360 | 360 | 0 | 16,384 | 10,000 | 20,000 | 2.000 | 1,572,864 | 2.000 | 2.000 | derived_baseline_profile |
| 10000 | multi | current-6a3df4f | 360 | 360 | 0 | 16,384 | 10,000 | 20,000 | 2.000 | 1,572,864 | 2.000 | 2.000 | measured |
| 10000 | single | baseline-c8aa082 | 360 | 360 | 0 | 16,384 | 10,000 | 10,000 | 1.000 | 786,432 | 1.000 | 1.000 | derived_baseline_profile |
| 10000 | single | current-6a3df4f | 360 | 360 | 0 | 16,384 | 10,000 | 10,000 | 1.000 | 786,432 | 1.000 | 1.000 | measured |
| 50000 | multi | baseline-c8aa082 | 360 | 360 | 0 | 65,536 | 50,000 | 100,000 | 2.000 | 6,291,456 | 2.000 | 2.000 | derived_baseline_profile |
| 50000 | multi | current-6a3df4f | 360 | 360 | 0 | 65,536 | 50,000 | 100,000 | 2.000 | 6,291,456 | 2.000 | 2.000 | measured |
| 50000 | single | baseline-c8aa082 | 360 | 360 | 0 | 65,536 | 50,000 | 50,000 | 1.000 | 3,145,728 | 1.000 | 1.000 | derived_baseline_profile |
| 50000 | single | current-6a3df4f | 360 | 360 | 0 | 65,536 | 50,000 | 50,000 | 1.000 | 3,145,728 | 1.000 | 1.000 | measured |
