# BubbleLOD rendered benchmark summary

- Backends: forward_plus (vulkan)
- Benchmark commit(s): fc03b61
- Cells: 6 (medians across independent trial processes; see summary.json for trial ranges)
- Frame/CPU/GPU values are milliseconds per presented frame. GPU `unavailable` means the backend exposes no GPU timer (JSON null, not zero).
- Draw calls and object monitors are raw Godot renderer counters; rendered instances are validated visible geometry instances (active visible meshes + visible MultiMesh per-layer instances).
- Geometry `source` = far visuals use original source meshes; `proxy` = far visuals use authored proxy meshes from the registered NodePath map (active nodes still use source meshes). `Reg ms`/`Setup ms` are one-time registration and world setup costs.

## forward_plus (vulkan)

- Adapter: `AMD Radeon (TM) R5 M330`; API: `1.2.170`
- Godot: `4.7.2-stable (official)`; OS: `Windows 10.0.19045`; CPU: `AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G`; logical cores: 2

### Frame timing and CPU/GPU

| Count | Archetype | Geometry | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 | Reg ms | Setup ms |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100000 | multi | proxy | frozen_far | 1/1 | 40.0 | 19.63 | 15.12 | 50.676 | 51.494 | 66.143 | 66.143 | 4.912 | 0.502 | 4.255 | 48.106 | 48.541 | 2.66 | 1630.3 |
| 100000 | multi | proxy | frozen_far_moving | 1/1 | 9.0 | 4.40 | 3.58 | 220.057 | 279.202 | 279.202 | 279.202 | 217.532 | 0.645 | 216.724 | 45.741 | 46.933 | 2.50 | 2098.7 |
| 100000 | multi | proxy | frozen_far_sparse | 1/1 | 34.0 | 16.87 | 10.18 | 58.861 | 65.459 | 98.258 | 98.258 | 18.292 | 0.468 | 17.662 | 47.537 | 48.347 | 2.39 | 1551.1 |
| 100000 | single | proxy | frozen_far | 1/1 | 39.0 | 19.30 | 15.76 | 51.443 | 52.914 | 63.433 | 63.433 | 4.938 | 0.471 | 4.323 | 49.036 | 50.000 | 0.43 | 840.8 |
| 100000 | single | proxy | frozen_far_moving | 1/1 | 11.0 | 5.49 | 4.48 | 174.685 | 223.009 | 223.009 | 223.009 | 174.720 | 0.416 | 174.157 | 43.779 | 50.623 | 0.59 | 2158.7 |
| 100000 | single | proxy | frozen_far_sparse | 1/1 | 36.0 | 17.94 | 12.32 | 55.017 | 63.893 | 81.198 | 81.198 | 11.454 | 0.445 | 10.864 | 48.707 | 50.007 | 0.84 | 1575.4 |

### Population, draw calls, rendered instances and memory

| Count | Archetype | Geometry | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Expected primitives | Static delta MB | Video delta MB |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100000 | multi | proxy | frozen_far | 0 | 100,000 | 0 | 0 | 2 | 200,000 | 200,000 | 3 | 8,200,000 | 8,200,000 | 52.6 | 49.0 |
| 100000 | multi | proxy | frozen_far_moving | 0 | 100,000 | 0 | 0 | 2 | 200,000 | 200,000 | 3 | 8,200,000 | 8,200,000 | 52.6 | 133.5 |
| 100000 | multi | proxy | frozen_far_sparse | 0 | 100,000 | 0 | 0 | 2 | 200,000 | 200,000 | 3 | 8,200,000 | 8,200,000 | 52.6 | 97.5 |
| 100000 | single | proxy | frozen_far | 0 | 100,000 | 0 | 0 | 1 | 100,000 | 100,000 | 1 | 8,000,000 | 8,000,000 | 28.7 | 37.3 |
| 100000 | single | proxy | frozen_far_moving | 0 | 100,000 | 0 | 0 | 1 | 100,000 | 100,000 | 1 | 8,000,000 | 8,000,000 | 28.7 | 79.5 |
| 100000 | single | proxy | frozen_far_sparse | 0 | 100,000 | 0 | 0 | 1 | 100,000 | 100,000 | 1 | 8,000,000 | 8,000,000 | 28.7 | 55.5 |
