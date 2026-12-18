# CPU benchmark baseline - 2026-12-18 (Phase 1)

This is the Phase 1 headless CPU baseline and profiler report for BubbleLOD. It records the existing benchmark on the unmodified extension code, the multi-count matrix, the stage profiler results, and the registration measurements. It does not measure rendering, GPU time, draw calls, or frame pacing; those belong to the separate rendered benchmark.

## Environment and method

- **Starting commit:** `df79c942c85b17ea232efcaea6aba35ec53106d1` (extension code); benchmark harness commit `f0353fb`.
- **After source state:** `70055d0` (stage profiler plus ObjectID guards for `PoolRoot`/far-layer instances); later commits in this pass only change CI and docs.
- **Machine:** AMD A9-9420 RADEON R5, 5 Compute Cores 2C+3G, 2 physical / 2 logical cores; 7.47 GB RAM; Windows 10 Home 10.0.19045; AMD Radeon R5 Graphics + R5 M330.
- **Godot:** 4.7.2-stable (official, `ed1daf0bf`), headless, Windows x86_64.
- **Build:** SCons 4.11.1, MinGW-w64 GCC 16.2.0 (`x86_64-ucrt-posix-seh`), `template_debug`, single precision, `simulation_profile=cpp`. Before DLL SHA-256 `6F6EE1875FB9F4D94EA11C5ED15C6D651FE9FF14EEA812F567EE781DAF4DED86`; after DLL SHA-256 `417101DF1DE036DF3A7436FD1375C861A6BAC7B5CA4D960EF7D0B5DACF1C7D98`.
- **Workload:** 10k/25k/50k/100k/250k entities in a 3000 x 3000 m field, focus sweeping a 300 m orbit for 240 forced ticks, one untimed warm-up tick for full modes. `kinematics` leaves focus unresolved; `far_off` uses `far_visual_radius=0`; `far_on` uses `far_visual_radius=450`. Single-mesh uses `Wanderer.tscn`; multi-mesh uses `far_visual_cases.gd`'s nested two-visible-mesh archetype.
- **Samples:** three independent processes per case; values below are medians across those runs of each run's statistic. The laptop was shared with normal desktop/browser/agent workload, so tails (p95/p99/max) and some multi-mesh medians show substantial host noise; treat differences smaller than this noise as inconclusive.
- **Commands:**

```shell
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --no-far
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --kinematics-only
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --archetype=multi
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --profile
godot --path demo --headless --script res://test/benchmark_registration.gd
```

## Single-mesh before/after (profiling disabled)

Values are ms per forced tick, shown as `p50 / p95 / p99 / max / mean`. `after` has stage profiling present but disabled (boolean guard only) and includes the ObjectID helper-node guards.

| Count | Mode | Before (df79c94) | After (profiling disabled) |
|---:|---|---|---|
| 10000 | kinematics | 0.031 / 0.032 / 0.037 / 0.081 / 0.031 | 0.031 / 0.033 / 0.037 / 0.082 / 0.032 |
| 10000 | far_off | 0.242 / 0.449 / 2.306 / 8.182 / 0.386 | 0.229 / 0.465 / 1.046 / 2.185 / 0.265 |
| 10000 | far_on | 0.525 / 0.668 / 0.804 / 1.922 / 0.537 | 0.600 / 0.916 / 1.327 / 3.832 / 0.734 |
| 25000 | kinematics | 0.099 / 0.147 / 0.189 / 0.251 / 0.118 | 0.072 / 0.092 / 0.268 / 0.361 / 0.078 |
| 25000 | far_off | 0.968 / 1.666 / 3.701 / 11.172 / 1.141 | 0.624 / 0.942 / 1.514 / 2.439 / 0.659 |
| 25000 | far_on | 1.694 / 2.670 / 3.970 / 10.936 / 2.007 | 1.678 / 2.660 / 3.743 / 4.238 / 1.808 |
| 50000 | kinematics | 0.474 / 0.517 / 0.579 / 0.620 / 0.480 | 0.382 / 0.565 / 2.904 / 21.511 / 0.521 |
| 50000 | far_off | 1.693 / 2.271 / 3.182 / 11.939 / 1.765 | 1.639 / 2.012 / 2.496 / 2.952 / 1.676 |
| 50000 | far_on | 3.409 / 4.444 / 6.090 / 11.122 / 3.585 | 3.549 / 4.829 / 7.105 / 26.761 / 3.945 |
| 100000 | kinematics | 0.579 / 0.655 / 0.726 / 0.805 / 0.590 | 0.666 / 0.949 / 10.540 / 31.672 / 1.007 |
| 100000 | far_off | 3.387 / 4.823 / 6.141 / 9.612 / 3.549 | 3.301 / 4.254 / 6.006 / 15.555 / 3.523 |
| 100000 | far_on | 7.088 / 8.793 / 11.240 / 19.083 / 7.333 | 6.869 / 8.316 / 11.241 / 15.061 / 7.140 |
| 250000 | kinematics | 1.427 / 1.977 / 3.480 / 7.314 / 1.532 | 1.459 / 2.048 / 2.563 / 3.582 / 1.606 |
| 250000 | far_off | 8.590 / 12.390 / 15.981 / 22.530 / 9.337 | 8.150 / 10.372 / 12.899 / 20.496 / 8.321 |
| 250000 | far_on | 17.212 / 21.588 / 35.691 / 44.498 / 17.807 | 16.841 / 21.155 / 24.146 / 36.632 / 17.343 |

On the primary single-mesh workload, after-disabled medians are within run-to-run noise of the before baseline at 100k and 250k (for example 100k far-on p50 `7.088 -> 6.869 ms`, 250k far-on p50 `17.212 -> 16.841 ms`, 250k far-off p50 `8.590 -> 8.150 ms`). No measurable disabled-profiling regression is evident in these samples.

## Multi-mesh before/after

The multi-mesh archetype has two visible static `MeshInstance3D` layers (plus one hidden mesh skipped by extraction). Values are `p50 / p95 / p99` ms.

| Count | Mode | Before baseline | After (profiling disabled, run A) | After (profiling enabled) |
|---:|---|---|---|---|
| 10000 | kinematics | 0.031 / 0.032 / 0.034 | 0.033 / 0.034 / 0.061 | 0.032 / 0.033 / 0.037 |
| 10000 | far_off | 0.269 / 0.395 / 0.579 | 0.268 / 0.393 / 0.507 | 0.317 / 0.717 / 1.492 |
| 10000 | far_on | 0.779 / 0.961 / 1.073 | 0.785 / 1.113 / 3.788 | 0.794 / 0.948 / 1.242 |
| 25000 | kinematics | 0.072 / 0.075 / 0.111 | 0.070 / 0.073 / 0.122 | 0.072 / 0.104 / 0.215 |
| 25000 | far_off | 0.791 / 1.038 / 2.395 | 1.128 / 2.968 / 12.970 | 0.873 / 1.427 / 3.116 |
| 25000 | far_on | 2.028 / 2.584 / 3.498 | 2.677 / 3.795 / 5.605 | 2.100 / 2.721 / 5.062 |
| 50000 | kinematics | 0.357 / 0.415 / 0.505 | 0.354 / 0.551 / 0.753 | 0.337 / 0.522 / 0.680 |
| 50000 | far_off | 2.045 / 2.443 / 3.332 | 2.094 / 3.286 / 4.871 | 2.083 / 2.581 / 3.481 |
| 50000 | far_on | 4.648 / 5.257 / 6.057 | 4.729 / 6.604 / 11.916 | 4.742 / 6.490 / 12.233 |
| 100000 | kinematics | 0.614 / 0.709 / 0.806 | 0.626 / 0.746 / 0.870 | 0.664 / 0.781 / 0.901 |
| 100000 | far_off | 4.031 / 4.925 / 7.448 | 4.882 / 17.823 / 38.570 | 4.112 / 5.272 / 8.257 |
| 100000 | far_on | 9.188 / 10.470 / 12.607 | 9.465 / 12.171 / 15.799 | 9.320 / 12.493 / 14.370 |
| 250000 | kinematics | 1.431 / 1.734 / 1.762 | 1.550 / 2.553 / 3.216 | 1.407 / 1.774 / 2.524 |
| 250000 | far_off | 9.687 / 10.822 / 11.714 | 11.060 / 36.129 / 64.469 | 9.739 / 11.333 / 12.865 |
| 250000 | far_on | 22.258 / 24.509 / 26.030 | 26.658 / 45.110 / 78.953 | 23.141 / 43.076 / 61.614 |

The multi-mesh matrix was hit by host contention/outliers (for example an after-disabled 100k far-off run had 17.8 ms p95 and 55.7 ms max); a second after-disabled rerun at 100k/250k far-on gave noisier p50s (11.36 / 24.11 ms), while the profiled run gave 9.31 / 23.13 ms p50. Use the stage breakdown below to compare work rather than relying on small multi-mesh total differences from this shared laptop.

## Stage profile - single-mesh (profiling enabled)

Medians across runs of per-tick stage medians, in ms. Stage columns are `total / integration / activation_scan / activation_sort / node_acquire / activation / deactivation / far_collect / far_transform_bounds / far_upload`.

| Count | Mode | total | integration | act_scan | act_sort | node_acq | activation | deactivation | far_collect | far_xform_bounds | far_upload |
|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | kinematics | 0.031 | 0.031 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 10000 | far_off | 0.242 | 0.032 | 0.083 | 0.000 | 0.002 | 0.043 | 0.072 | 0.000 | 0.000 | 0.000 |
| 10000 | far_on | 0.604 | 0.040 | 0.082 | 0.001 | 0.002 | 0.056 | 0.120 | 0.183 | 0.097 | 0.015 |
| 25000 | kinematics | 0.105 | 0.104 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 25000 | far_off | 0.679 | 0.093 | 0.197 | 0.001 | 0.005 | 0.115 | 0.258 | 0.000 | 0.000 | 0.000 |
| 25000 | far_on | 1.633 | 0.112 | 0.196 | 0.001 | 0.005 | 0.127 | 0.350 | 0.469 | 0.323 | 0.031 |
| 50000 | kinematics | 0.470 | 0.468 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 50000 | far_off | 1.622 | 0.271 | 0.420 | 0.001 | 0.011 | 0.236 | 0.651 | 0.000 | 0.000 | 0.000 |
| 50000 | far_on | 3.538 | 0.392 | 0.428 | 0.002 | 0.013 | 0.275 | 0.695 | 0.962 | 0.744 | 0.070 |
| 100000 | kinematics | 0.590 | 0.588 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 100000 | far_off | 3.431 | 0.671 | 0.844 | 0.003 | 0.032 | 0.503 | 1.269 | 0.000 | 0.000 | 0.000 |
| 100000 | far_on | 6.879 | 0.569 | 0.845 | 0.003 | 0.033 | 0.518 | 1.291 | 1.929 | 1.507 | 0.121 |
| 250000 | kinematics | 1.409 | 1.406 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 250000 | far_off | 8.411 | 1.592 | 2.098 | 0.012 | 0.084 | 1.325 | 3.294 | 0.000 | 0.000 | 0.000 |
| 250000 | far_on | 19.282 | 1.561 | 2.201 | 0.013 | 0.095 | 1.451 | 3.756 | 5.018 | 4.077 | 0.293 |

## Stage profile - multi-mesh (profiling enabled)

Same columns and units as the single-mesh stage table.

| Count | Mode | total | integration | act_scan | act_sort | node_acq | activation | deactivation | far_collect | far_xform_bounds | far_upload |
|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | kinematics | 0.031 | 0.031 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 10000 | far_off | 0.316 | 0.032 | 0.082 | 0.000 | 0.001 | 0.077 | 0.103 | 0.000 | 0.000 | 0.000 |
| 10000 | far_on | 0.789 | 0.040 | 0.082 | 0.001 | 0.001 | 0.086 | 0.154 | 0.183 | 0.187 | 0.029 |
| 25000 | kinematics | 0.071 | 0.071 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 25000 | far_off | 0.869 | 0.103 | 0.199 | 0.001 | 0.004 | 0.201 | 0.344 | 0.000 | 0.000 | 0.000 |
| 25000 | far_on | 2.092 | 0.121 | 0.198 | 0.001 | 0.003 | 0.197 | 0.416 | 0.472 | 0.575 | 0.056 |
| 50000 | kinematics | 0.329 | 0.326 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 50000 | far_off | 2.078 | 0.420 | 0.422 | 0.002 | 0.011 | 0.414 | 0.786 | 0.000 | 0.000 | 0.000 |
| 50000 | far_on | 4.734 | 0.290 | 0.444 | 0.002 | 0.012 | 0.444 | 0.837 | 0.979 | 1.524 | 0.137 |
| 100000 | kinematics | 0.659 | 0.656 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 100000 | far_off | 4.106 | 0.683 | 0.845 | 0.003 | 0.031 | 0.877 | 1.581 | 0.000 | 0.000 | 0.000 |
| 100000 | far_on | 9.312 | 0.572 | 0.847 | 0.003 | 0.031 | 0.861 | 1.580 | 1.937 | 3.068 | 0.251 |
| 250000 | kinematics | 1.403 | 1.399 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| 250000 | far_off | 9.732 | 1.438 | 2.071 | 0.013 | 0.077 | 2.028 | 3.833 | 0.000 | 0.000 | 0.000 |
| 250000 | far_on | 23.134 | 1.531 | 2.131 | 0.013 | 0.081 | 2.106 | 3.978 | 4.854 | 7.729 | 0.524 |

## Registration and eager far-visual extraction

`benchmark_registration.gd`: `pool=0` is the median of 200 registrations (`mean / median / p95 / max` in microseconds) after warm-up; `pool=512` is the median of three fresh-manager registrations in milliseconds with Godot static-memory delta bytes. `far=off` sets `far_visual_radius=0`; `far=on` sets 450. Registration extracts far layers regardless of the radius.

| Run | Archetype | Far | pool=0 mean / median / p95 / max us | pool=512 median ms | static delta bytes |
|---|---|---|---|---:|---:|
| Before | single | off | 25.43 / 22.0 / 33.0 / 220.0 | 8.287 | 1437356 |
| Before | single | on | 28.56 / 25.0 / 45.0 / 230.0 | 8.302 | 1437356 |
| Before | multi | off | 63.42 / 61.0 / 71.0 / 169.0 | 31.894 | 5770736 |
| Before | multi | on | 84.00 / 82.0 / 101.0 / 129.0 | 31.658 | 5770736 |
| After | single | off | 30.61 / 29.0 / 38.0 / 64.0 | 10.807 | 1437356 |
| After | single | on | 30.71 / 29.0 / 42.0 / 59.0 | 10.272 | 1437356 |
| After | multi | off | 84.62 / 82.0 / 110.0 / 141.0 | 33.992 | 5770736 |
| After | multi | on | 83.61 / 82.0 / 91.0 / 156.0 | 34.060 | 5770736 |

Far on/off registration cost and static memory are effectively identical at both pool sizes, confirming that far-visual layers are extracted eagerly even when `far_visual_radius = 0`. Multi-mesh registration is about 2.8x the single-mesh `pool=0` time and about 4x the `pool=512` static delta in this sample, with 512-node pool instantiation dominating realistic registration cost.

## What the measurements show

- **Far-band CPU work is substantial on the full tick.** At 100k single-mesh far-on, `far_collect` (1.93 ms) + `far_transform_bounds` (1.51 ms) + `far_upload` (0.12 ms) account for about half of the 6.88 ms tick. At 250k far-on single-mesh, `far_collect` is 5.02 ms and `far_transform_bounds` is 4.08 ms of a 19.28 ms profiled tick.
- **Multi-mesh multiplies transform/bounds work, not band collection.** At 250k far-on, total rises from 19.28 ms (single) to 23.13 ms (multi), and `far_transform_bounds` rises from 4.08 to 7.73 ms while `far_collect` stays ~4.85-5.02 ms (entities are collected once per archetype and then transformed once per layer).
- **Other large stages:** activation candidate scan (2.20 ms at 250k), deactivation (3.76 ms), activation (1.45 ms), and frozen integration (1.56 ms). Sorting is negligible (0.013 ms) and node acquisition is small (0.095 ms). `deactivation` still bundles write-back, hooks, parking and `entity_deactivated`; it needs sub-stage splitting before optimizing it.
- **Tail latency is noisy on this laptop.** p95/p99/max vary widely between runs and modes; the medians and stage breakdown are the reliable baseline here, not the extreme tails. No GPU or FPS claims follow from these headless numbers.
- **Registration is not a large hot path** relative to per-tick far work, but eager extraction at `far_visual_radius=0` is confirmed and could be made lazy if a real workload registers many unused archetypes.

The separate rendered benchmark should be the next task before any spatial chunking or index work: CPU data identifies far collection/transform/bounds and multi-layer cost as candidates, but chunking and rendered frame pacing require GPU/draw-call/frame-time evidence under a real rendering context.
