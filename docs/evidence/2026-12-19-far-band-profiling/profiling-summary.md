# Far-band CPU profiling summary - 2026-12-19

- Source commit: `88e82972cd4ef80f102383f7ead28c7948673da9` (tracked tree clean at measurement: True)
- Scenario: `frozen_far_static` (all entities in far band, fixed focus, zero velocity; unchanged/no-op ticks); proxy benchmark geometry, matching rendered benchmark field/seed.
- Each case: 1 setup tick (captured separately) + 120 steady ticks with profiling enabled + 120 steady ticks with profiling disabled; 3 independent processes per backend. Values are medians across the 3 per-run medians (ranges in `profiling-summary.json`).
- Profiling-enabled collection uses a profiling-only resolution pass and 256-entity chunked transform/populate/bounds path; timings include that instrumentation overhead. The disabled tick column is the normal-path control and has no profiling clock calls.

## headless - 4.7.2-stable (official), AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G, 2 logical cores

| Arch | Count | Disabled tick ms | Profiled total ms | Collect total | Reset | Archetype resolve | Slot collect | Layer prepare | Transform | Buffer populate | Bounds | Buffer upload | Far upload total |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10000 | 2.007 | 2.393 | 0.252 | 0.000 | 0.138 | 0.111 | 0.002 | 1.316 | 0.097 | 0.353 | 0.189 | 0.198 |
| single | 25000 | 4.972 | 5.857 | 0.641 | 0.000 | 0.348 | 0.291 | 0.004 | 3.306 | 0.231 | 0.888 | 0.351 | 0.365 |
| single | 50000 | 10.247 | 11.884 | 1.227 | 0.000 | 0.644 | 0.583 | 0.005 | 6.641 | 0.467 | 1.776 | 0.765 | 0.779 |
| multi | 10000 | 3.752 | 4.424 | 0.252 | 0.000 | 0.140 | 0.111 | 0.005 | 2.676 | 0.198 | 0.709 | 0.374 | 0.387 |
| multi | 25000 | 9.263 | 10.851 | 0.638 | 0.000 | 0.344 | 0.289 | 0.007 | 6.747 | 0.468 | 1.775 | 0.716 | 0.736 |
| multi | 50000 | 18.846 | 21.974 | 1.233 | 0.000 | 0.643 | 0.583 | 0.008 | 13.547 | 0.945 | 3.562 | 1.572 | 1.594 |

| Arch | Count | Slots scanned | Frozen slots scanned | Far entities | Dirty entities | Layers | Transforms written | Uploads | AABB updates | Buffer capacity | Reallocations (steady/setup) | Upload bytes/tick | Visibility writes (steady/setup) | Visibility changes (steady/setup) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10000 | 16,384 | 10,000 | 10,000 | 10,000 | 1 | 10,000 | 1 | 1 | 16,384 | 0/1 | 786,432 | 1/2 | 0/2 |
| single | 25000 | 32,768 | 25,000 | 25,000 | 25,000 | 1 | 25,000 | 1 | 1 | 32,768 | 0/1 | 1,572,864 | 1/2 | 0/2 |
| single | 50000 | 65,536 | 50,000 | 50,000 | 50,000 | 1 | 50,000 | 1 | 1 | 65,536 | 0/1 | 3,145,728 | 1/2 | 0/2 |
| multi | 10000 | 16,384 | 10,000 | 10,000 | 10,000 | 2 | 20,000 | 2 | 2 | 32,768 | 0/2 | 1,572,864 | 2/4 | 0/4 |
| multi | 25000 | 32,768 | 25,000 | 25,000 | 25,000 | 2 | 50,000 | 2 | 2 | 65,536 | 0/2 | 3,145,728 | 2/4 | 0/4 |
| multi | 50000 | 65,536 | 50,000 | 50,000 | 50,000 | 2 | 100,000 | 2 | 2 | 131,072 | 0/2 | 6,291,456 | 2/4 | 0/4 |

## windowed - 4.7.2-stable (official), AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G, 2 logical cores

| Arch | Count | Disabled tick ms | Profiled total ms | Collect total | Reset | Archetype resolve | Slot collect | Layer prepare | Transform | Buffer populate | Bounds | Buffer upload | Far upload total |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10000 | 2.051 | 2.430 | 0.252 | 0.000 | 0.139 | 0.111 | 0.003 | 1.321 | 0.095 | 0.354 | 0.222 | 0.232 |
| single | 25000 | 5.045 | 5.888 | 0.613 | 0.000 | 0.325 | 0.288 | 0.004 | 3.307 | 0.230 | 0.885 | 0.445 | 0.459 |
| single | 50000 | 10.089 | 11.785 | 1.234 | 0.000 | 0.639 | 0.588 | 0.006 | 6.642 | 0.464 | 1.772 | 0.840 | 0.857 |
| multi | 10000 | 3.768 | 4.431 | 0.265 | 0.000 | 0.140 | 0.124 | 0.005 | 2.678 | 0.191 | 0.710 | 0.355 | 0.371 |
| multi | 25000 | 9.407 | 10.982 | 0.615 | 0.000 | 0.319 | 0.291 | 0.007 | 6.736 | 0.459 | 1.775 | 0.886 | 0.912 |
| multi | 50000 | 18.790 | 21.891 | 1.233 | 0.000 | 0.640 | 0.587 | 0.008 | 13.525 | 0.926 | 3.558 | 1.679 | 1.708 |

| Arch | Count | Slots scanned | Frozen slots scanned | Far entities | Dirty entities | Layers | Transforms written | Uploads | AABB updates | Buffer capacity | Reallocations (steady/setup) | Upload bytes/tick | Visibility writes (steady/setup) | Visibility changes (steady/setup) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10000 | 16,384 | 10,000 | 10,000 | 10,000 | 1 | 10,000 | 1 | 1 | 16,384 | 0/1 | 786,432 | 1/2 | 0/2 |
| single | 25000 | 32,768 | 25,000 | 25,000 | 25,000 | 1 | 25,000 | 1 | 1 | 32,768 | 0/1 | 1,572,864 | 1/2 | 0/2 |
| single | 50000 | 65,536 | 50,000 | 50,000 | 50,000 | 1 | 50,000 | 1 | 1 | 65,536 | 0/1 | 3,145,728 | 1/2 | 0/2 |
| multi | 10000 | 16,384 | 10,000 | 10,000 | 10,000 | 2 | 20,000 | 2 | 2 | 32,768 | 0/2 | 1,572,864 | 2/4 | 0/4 |
| multi | 25000 | 32,768 | 25,000 | 25,000 | 25,000 | 2 | 50,000 | 2 | 2 | 65,536 | 0/2 | 3,145,728 | 2/4 | 0/4 |
| multi | 50000 | 65,536 | 50,000 | 50,000 | 50,000 | 2 | 100,000 | 2 | 2 | 131,072 | 0/2 | 6,291,456 | 2/4 | 0/4 |

## Setup tick counters

| Backend | Arch | Count | Setup capacity | Setup reallocations | Setup upload bytes | Setup grow ms | Setup upload ms | Setup visibility writes/changes |
|---|---|---:|---:|---:|---:|---:|---:|---|
| headless | single | 10000 | 16,384 | 1 | 786,432 | 0.549 | 0.565 | 2/2 |
| headless | single | 25000 | 32,768 | 1 | 1,572,864 | 0.663 | 0.661 | 2/2 |
| headless | single | 50000 | 65,536 | 1 | 3,145,728 | 1.620 | 1.652 | 2/2 |
| headless | multi | 10000 | 32,768 | 2 | 1,572,864 | 1.046 | 1.063 | 4/4 |
| headless | multi | 25000 | 65,536 | 2 | 3,145,728 | 1.444 | 1.541 | 4/4 |
| headless | multi | 50000 | 131,072 | 2 | 6,291,456 | 3.385 | 3.207 | 4/4 |
| windowed | single | 10000 | 16,384 | 1 | 786,432 | 2.837 | 1.544 | 2/2 |
| windowed | single | 25000 | 32,768 | 1 | 1,572,864 | 3.921 | 2.852 | 2/2 |
| windowed | single | 50000 | 65,536 | 1 | 3,145,728 | 7.608 | 5.667 | 2/2 |
| windowed | multi | 10000 | 32,768 | 2 | 1,572,864 | 6.028 | 3.062 | 4/4 |
| windowed | multi | 25000 | 65,536 | 2 | 3,145,728 | 7.493 | 5.889 | 4/4 |
| windowed | multi | 50000 | 131,072 | 2 | 6,291,456 | 16.046 | 11.593 | 4/4 |
