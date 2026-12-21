# BubbleLOD rendered benchmark summary

- Backends: mobile (vulkan)
- Benchmark commit(s): fc03b61
- Cells: 14 (medians across independent trial processes; see summary.json for trial ranges)
- Frame/CPU/GPU values are milliseconds per presented frame. GPU `unavailable` means the backend exposes no GPU timer (JSON null, not zero).
- Draw calls and object monitors are raw Godot renderer counters; rendered instances are validated visible geometry instances (active visible meshes + visible MultiMesh per-layer instances).
- Geometry `source` = far visuals use original source meshes; `proxy` = far visuals use authored proxy meshes from the registered NodePath map (active nodes still use source meshes). `Reg ms`/`Setup ms` are one-time registration and world setup costs.

## mobile (vulkan)

- Adapter: `AMD Radeon (TM) R5 M330`; API: `1.2.170`
- Godot: `4.7.2-stable (official)`; OS: `Windows 10.0.19045`; CPU: `AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G`; logical cores: 2

### Frame timing and CPU/GPU

| Count | Archetype | Geometry | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 | Reg ms | Setup ms |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | proxy | frozen_far | 1/1 | 484.0 | 161.11 | 118.72 | 6.190 | 6.635 | 6.826 | 12.934 | 0.645 | 0.487 | 0.077 | 3.855 | 4.041 | 2.32 | 225.8 |
| 10000 | multi | proxy | frozen_far_moving | 1/1 | 459.0 | 152.82 | 84.35 | 6.388 | 9.087 | 9.737 | 16.906 | 1.703 | 0.450 | 1.171 | 3.879 | 4.052 | 2.30 | 280.2 |
| 10000 | multi | proxy | frozen_far_sparse | 1/1 | 466.0 | 155.15 | 111.93 | 6.391 | 7.155 | 7.520 | 12.966 | 0.820 | 0.471 | 0.266 | 3.866 | 4.045 | 2.29 | 227.6 |
| 10000 | multi | proxy | mixed | 1/1 | 230.0 | 76.36 | 46.88 | 13.051 | 13.468 | 14.241 | 27.274 | 5.389 | 4.786 | 0.509 | 10.574 | 10.849 | 2.56 | 326.8 |
| 10000 | multi | proxy | mixed_moving | 1/1 | 228.0 | 75.93 | 43.29 | 13.079 | 13.768 | 14.657 | 30.199 | 6.576 | 4.717 | 1.753 | 10.568 | 10.858 | 2.64 | 421.9 |
| 10000 | multi | proxy | mixed_sparse | 1/1 | 229.0 | 76.21 | 49.87 | 13.076 | 13.657 | 13.962 | 25.543 | 5.723 | 4.925 | 0.697 | 10.567 | 10.865 | 3.03 | 306.8 |
| 10000 | multi | proxy | transitions | 1/1 | 470.0 | 156.41 | 72.40 | 6.336 | 6.743 | 10.878 | 19.351 | 0.714 | 0.476 | 0.169 | 3.885 | 4.043 | 2.36 | 249.1 |
| 10000 | single | proxy | frozen_far | 1/1 | 502.0 | 167.10 | 135.90 | 5.982 | 6.236 | 6.469 | 10.537 | 0.608 | 0.476 | 0.062 | 3.540 | 3.618 | 0.36 | 225.1 |
| 10000 | single | proxy | frozen_far_moving | 1/1 | 492.0 | 163.83 | 95.42 | 6.025 | 7.673 | 8.391 | 16.518 | 1.355 | 0.450 | 0.822 | 3.619 | 3.718 | 0.67 | 393.0 |
| 10000 | single | proxy | frozen_far_sparse | 1/1 | 491.0 | 163.47 | 124.84 | 6.087 | 6.514 | 6.687 | 11.540 | 0.719 | 0.452 | 0.187 | 3.594 | 3.687 | 0.86 | 319.0 |
| 10000 | single | proxy | mixed | 1/1 | 237.0 | 78.96 | 55.93 | 12.796 | 13.390 | 13.501 | 22.136 | 2.177 | 1.523 | 0.558 | 10.136 | 10.778 | 0.87 | 422.5 |
| 10000 | single | proxy | mixed_moving | 1/1 | 237.0 | 78.85 | 53.95 | 12.892 | 13.380 | 13.500 | 23.401 | 3.336 | 1.566 | 1.669 | 10.152 | 10.779 | 0.60 | 414.8 |
| 10000 | single | proxy | mixed_sparse | 1/1 | 238.0 | 79.23 | 58.50 | 12.754 | 13.401 | 13.607 | 20.496 | 2.258 | 1.547 | 0.614 | 10.144 | 10.781 | 0.61 | 357.2 |
| 10000 | single | proxy | transitions | 1/1 | 493.0 | 164.09 | 98.65 | 6.039 | 6.535 | 7.588 | 15.540 | 0.650 | 0.457 | 0.118 | 3.651 | 3.928 | 0.58 | 354.0 |

### Population, draw calls, rendered instances and memory

| Count | Archetype | Geometry | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Expected primitives | Static delta MB | Video delta MB |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | proxy | frozen_far | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 2 | 820,000 | 820,000 | 11.2 | 13.0 |
| 10000 | multi | proxy | frozen_far_moving | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 2 | 820,000 | 820,000 | 11.1 | 13.5 |
| 10000 | multi | proxy | frozen_far_sparse | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 2 | 820,000 | 820,000 | 11.1 | 13.5 |
| 10000 | multi | proxy | mixed | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 1,386 | 3,394,488 | 3,394,488 | 20.4 | 11.5 |
| 10000 | multi | proxy | mixed_moving | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 1,386 | 3,394,488 | 3,394,488 | 20.4 | 12.7 |
| 10000 | multi | proxy | mixed_sparse | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 1,386 | 3,394,488 | 3,394,488 | 20.4 | 12.7 |
| 10000 | multi | proxy | transitions | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 2 | 820,000 | 820,000 | 11.1 | 13.5 |
| 10000 | single | proxy | frozen_far | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 8.3 | 11.7 |
| 10000 | single | proxy | frozen_far_moving | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 8.3 | 12.0 |
| 10000 | single | proxy | frozen_far_sparse | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 8.3 | 12.0 |
| 10000 | single | proxy | mixed | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 3,380,288 | 3,380,288 | 10.7 | 10.9 |
| 10000 | single | proxy | mixed_moving | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 3,380,288 | 3,380,288 | 10.7 | 11.1 |
| 10000 | single | proxy | mixed_sparse | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 3,380,288 | 3,380,288 | 10.7 | 11.1 |
| 10000 | single | proxy | transitions | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 8.3 | 12.0 |
