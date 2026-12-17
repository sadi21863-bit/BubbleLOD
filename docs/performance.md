# Performance notes

BubbleLOD is measured with a headless benchmark that drives the same ticks the manager runs in a game. This page explains what the numbers mean and how to reproduce them; the recorded envelope lives in [`architecture.md`](architecture.md#performance-envelope).

## What the benchmark measures

- **Spawn cost** — wall time to create the requested entity count in the SoA store.
- **Tick p50 / p95** — CPU time per simulation tick, across 240 forced ticks, with the focus orbiting at 300 m.
- **Band counts** — how many entities were active, frozen, and uploaded to the far-visual band.

The far band is optional. Run with `--no-far` to measure the tier swap without the MultiMesh upload.

## Running it

```shell
godot --path demo --headless --script res://test/benchmark.gd
godot --path demo --headless --script res://test/benchmark.gd -- --count=250000 --no-far
godot --path demo --headless --script res://test/benchmark.gd -- --kinematics-only
```

`--count` sets the entity count (default 100,000), `--no-far` disables the far-visual band, and `--kinematics-only` measures frozen integration alone. The script needs a built library; see the [Building section](https://github.com/sadi21863-bit/BubbleLOD#building) in the repository README.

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

Benchmark reports from other CPUs, operating systems, Godot versions and devices are collected in GitHub issue [#5](https://github.com/sadi21863-bit/BubbleLOD/issues/5).
