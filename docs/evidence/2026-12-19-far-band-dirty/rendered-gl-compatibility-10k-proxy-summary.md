# BubbleLOD rendered benchmark summary

- Backends: gl_compatibility (opengl3_angle)
- Benchmark commit(s): fc03b61
- Cells: 14 (medians across independent trial processes; see summary.json for trial ranges)
- Frame/CPU/GPU values are milliseconds per presented frame. GPU `unavailable` means the backend exposes no GPU timer (JSON null, not zero).
- Draw calls and object monitors are raw Godot renderer counters; rendered instances are validated visible geometry instances (active visible meshes + visible MultiMesh per-layer instances).
- Geometry `source` = far visuals use original source meshes; `proxy` = far visuals use authored proxy meshes from the registered NodePath map (active nodes still use source meshes). `Reg ms`/`Setup ms` are one-time registration and world setup costs.

## gl_compatibility (opengl3_angle)

- Adapter: `ANGLE (AMD, AMD Radeon (TM) R5 M330 (0x00006660) Direct3D11 vs_5_0 ps_5_0, D3D11-27.20.20903.8001)`; API: `OpenGL ES 3.0 (ANGLE 2.1.1 git hash: aaebda1c5a40)`
- Godot: `4.7.2-stable (official)`; OS: `Windows 10.0.19045`; CPU: `AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G`; logical cores: 2

### Frame timing and CPU/GPU

| Count | Archetype | Geometry | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 | Reg ms | Setup ms |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | proxy | frozen_far | 1/1 | 447.0 | 148.77 | 58.69 | 6.695 | 8.196 | 8.682 | 20.814 | 1.107 | 0.966 | 0.069 | unavailable | unavailable | 1.67 | 180.2 |
| 10000 | multi | proxy | frozen_far_moving | 1/1 | 378.0 | 125.93 | 52.72 | 6.921 | 12.153 | 15.277 | 19.164 | 2.836 | 0.995 | 1.747 | unavailable | unavailable | 1.36 | 226.5 |
| 10000 | multi | proxy | frozen_far_sparse | 1/1 | 435.0 | 144.84 | 53.20 | 6.777 | 8.430 | 9.845 | 23.288 | 1.406 | 0.983 | 0.334 | unavailable | unavailable | 1.48 | 179.6 |
| 10000 | multi | proxy | mixed | 1/1 | 122.0 | 40.57 | 30.77 | 24.030 | 29.016 | 31.278 | 32.494 | 22.011 | 20.938 | 0.940 | unavailable | unavailable | 1.30 | 254.0 |
| 10000 | multi | proxy | mixed_moving | 1/1 | 97.0 | 32.15 | 18.35 | 28.087 | 41.722 | 54.490 | 54.490 | 28.421 | 23.176 | 5.082 | unavailable | unavailable | 1.31 | 302.6 |
| 10000 | multi | proxy | mixed_sparse | 1/1 | 122.0 | 40.66 | 31.00 | 24.249 | 28.163 | 31.008 | 32.254 | 21.890 | 20.272 | 1.474 | unavailable | unavailable | 1.37 | 252.7 |
| 10000 | multi | proxy | transitions | 1/1 | 438.0 | 145.91 | 54.35 | 6.725 | 8.230 | 13.170 | 22.096 | 1.243 | 0.983 | 0.185 | unavailable | unavailable | 1.71 | 194.4 |
| 10000 | single | proxy | frozen_far | 1/1 | 440.0 | 146.39 | 54.41 | 6.722 | 7.952 | 8.754 | 22.293 | 1.042 | 0.896 | 0.070 | unavailable | unavailable | 0.62 | 197.2 |
| 10000 | single | proxy | frozen_far_moving | 1/1 | 404.0 | 134.64 | 52.08 | 6.862 | 9.866 | 10.881 | 23.098 | 2.130 | 0.825 | 1.211 | unavailable | unavailable | 0.56 | 218.4 |
| 10000 | single | proxy | frozen_far_sparse | 1/1 | 436.0 | 145.18 | 54.29 | 6.780 | 8.337 | 8.907 | 22.721 | 1.156 | 0.862 | 0.216 | unavailable | unavailable | 0.55 | 168.7 |
| 10000 | single | proxy | mixed | 1/1 | 183.0 | 60.52 | 33.20 | 16.421 | 17.047 | 25.600 | 30.119 | 7.874 | 7.054 | 0.716 | unavailable | unavailable | 0.91 | 189.1 |
| 10000 | single | proxy | mixed_moving | 1/1 | 179.0 | 59.36 | 37.90 | 16.506 | 20.129 | 22.444 | 26.384 | 10.291 | 7.953 | 2.224 | unavailable | unavailable | 0.69 | 253.9 |
| 10000 | single | proxy | mixed_sparse | 1/1 | 180.0 | 60.00 | 34.65 | 16.549 | 17.300 | 27.824 | 28.862 | 7.749 | 6.783 | 0.872 | unavailable | unavailable | 0.68 | 186.1 |
| 10000 | single | proxy | transitions | 1/1 | 431.0 | 143.47 | 56.45 | 6.872 | 8.147 | 9.521 | 22.097 | 1.149 | 0.930 | 0.141 | unavailable | unavailable | 0.69 | 189.7 |

### Population, draw calls, rendered instances and memory

| Count | Archetype | Geometry | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Expected primitives | Static delta MB | Video delta MB |
|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | proxy | frozen_far | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 3 | 820,000 | 820,000 | 10.2 | 1.8 |
| 10000 | multi | proxy | frozen_far_moving | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 3 | 820,000 | 820,000 | 10.2 | 1.8 |
| 10000 | multi | proxy | frozen_far_sparse | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 3 | 820,000 | 820,000 | 10.2 | 1.8 |
| 10000 | multi | proxy | mixed | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 2,079 | 3,394,488 | 3,394,488 | 19.2 | 1.0 |
| 10000 | multi | proxy | mixed_moving | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 2,079 | 3,394,488 | 3,394,488 | 19.2 | 1.0 |
| 10000 | multi | proxy | mixed_sparse | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 2,079 | 3,394,488 | 3,394,488 | 19.2 | 1.0 |
| 10000 | multi | proxy | transitions | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 3 | 820,000 | 820,000 | 10.2 | 1.8 |
| 10000 | single | proxy | frozen_far | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 7.2 | 1.0 |
| 10000 | single | proxy | frozen_far_moving | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 7.2 | 1.0 |
| 10000 | single | proxy | frozen_far_sparse | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 7.2 | 1.0 |
| 10000 | single | proxy | mixed | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 3,380,288 | 3,380,288 | 9.5 | 0.6 |
| 10000 | single | proxy | mixed_moving | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 3,380,288 | 3,380,288 | 9.5 | 0.6 |
| 10000 | single | proxy | mixed_sparse | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 3,380,288 | 3,380,288 | 9.5 | 0.6 |
| 10000 | single | proxy | transitions | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 800,000 | 800,000 | 7.2 | 1.0 |
