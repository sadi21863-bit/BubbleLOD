# Performance notes

BubbleLOD is measured with a headless benchmark that drives the same ticks the manager runs in a game. This page explains what the numbers mean and how to reproduce them; the recorded envelope lives in [`architecture.md`](architecture.md#performance-envelope).

## What the benchmark measures

- **Spawn cost** — wall time to create the requested entity count in the SoA store.
- **Tick p50 / p95 / p99 / max / mean** — CPU time per simulation tick, across 240 forced ticks, with the focus orbiting at 300 m.
- **Band counts** — how many entities were active, frozen, and uploaded to the far-visual band.
- **Stage profile (optional)** — per-tick timings for integration, activation scan/sort, node acquisition/activation, deactivation, far collection, far transform/bounds generation, and MultiMesh upload, enabled with `--profile` (`set_profiling_enabled(true)`).
- **Multi-mesh and registration** — `--archetype=multi` runs the two-visible-mesh test archetype; `benchmark_registration.gd` measures `pool=0` and `pool=512` registration with far visuals on/off.

The far band is optional. Run with `--no-far` to measure the tier swap without the MultiMesh upload. The headless benchmark is CPU-only; it does not measure rendered FPS, GPU time, or draw calls.

## Running it

```shell
godot --path demo --headless --script res://test/benchmark.gd
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --no-far
godot --path demo --headless --script res://test/benchmark.gd -- --kinematics-only
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --archetype=multi
godot --path demo --headless --script res://test/benchmark.gd -- --count=100000 --profile
godot --path demo --headless --script res://test/benchmark_registration.gd
```

`--count` sets the entity count (default 100,000), `--no-far` disables the far-visual band, `--kinematics-only` measures frozen integration alone, `--archetype=multi` swaps in the multi-mesh test scene, and `--profile` enables stage timings. The script needs a built library; see the [Building section](https://github.com/sadi21863-bit/BubbleLOD#building) in the repository README.

The 2026-12-18 multi-count CPU baseline, before/after profiler comparison, stage breakdown and registration measurements are in [`benchmark-baseline-2026-12-18.md`](benchmark-baseline-2026-12-18.md). It records environment, method, raw medians, and the shared-laptop noise caveat.

## Reading the numbers

- The recorded envelope uses a 512-node pool and 240 forced ticks on a Windows desktop with Godot 4.7.2 in single precision.
- The CPU model of the development laptop was not recorded, so treat the numbers as relative, not absolute.
- The p95 values are much larger than the medians because the first far-visual tick includes MultiMesh allocation and the buffer is re-uploaded as entities move between tiers.
- The demo scene (10,000 entities) is the low end of the range; 100,000 is the stress case.
- These are desktop numbers on an old laptop CPU, not mobile ones. 100,000 entities is beyond the recommended count for a 60 Hz tick on the target Android hardware.

## Practical guidance

- Raise `activate_radius` only as far as gameplay needs; every active entity is a scene node.
- Set `pool_max_size` when memory matters, and connect `pool_exhausted` to see when the cap is reached.
- Disable the far band (`far_visual_radius = 0`) if distant entities are not visible in your camera setup.
- Measure on your target hardware. The benchmark is CPU-side; GPU cost depends on the MultiMesh instance count and your materials.

## Community results

Benchmark reports from other CPUs, operating systems, Godot versions and devices are collected in GitHub issue [#5](https://github.com/sadi21863-bit/BubbleLOD/issues/5). The 2026-12-18 baseline was collected on an AMD A9-9420 (2 cores/2 threads, 7.47 GB RAM, Windows 10 19045) with Godot 4.7.2 headless and MinGW-w64 GCC 16.2.0; do not compare headless CPU numbers with rendered FPS or mobile results.
