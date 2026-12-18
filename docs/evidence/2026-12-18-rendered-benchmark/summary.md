# BubbleLOD rendered benchmark summary

- Backends: forward_plus (vulkan), gl_compatibility (opengl3_angle), mobile (vulkan)
- Benchmark commit(s): 3d2cb5bac781c9557216572e8ec275a92dc2696d
- Cells: 50 (medians across independent trial processes; see summary.json for trial ranges)
- Frame/CPU/GPU values are milliseconds per presented frame. GPU `unavailable` means the backend exposes no GPU timer (JSON null, not zero).
- Draw calls and object monitors are raw Godot renderer counters; rendered instances are validated visible geometry instances (active visible meshes + visible MultiMesh per-layer instances).

## forward_plus (vulkan)

- Adapter: `AMD Radeon (TM) R5 M330`; API: `1.2.170`
- Godot: `4.7.2-stable (official)`; OS: `Windows 10.0.19045`; CPU: `AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G`; logical cores: 2

### Frame timing and CPU/GPU

| Count | Archetype | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | active_only | 3/3 | 17.0 | 5.60 | 5.54 | 178.626 | 180.346 | 180.346 | 180.346 | 78.744 | 32.655 | 45.940 | 176.087 | 177.142 |
| 10000 | multi | frozen_far | 3/3 | 16.0 | 5.26 | 5.22 | 190.589 | 191.616 | 191.616 | 191.616 | 36.460 | 0.637 | 35.415 | 185.655 | 186.116 |
| 10000 | multi | frozen_no_far | 3/3 | 796.0 | 265.25 | 164.08 | 3.748 | 4.735 | 5.713 | 6.512 | 0.728 | 0.600 | 0.047 | 1.424 | 1.426 |
| 10000 | multi | mixed | 3/3 | 25.0 | 8.16 | 8.10 | 122.453 | 123.158 | 123.526 | 123.526 | 23.934 | 2.357 | 21.332 | 119.119 | 119.419 |
| 10000 | single | active_only | 3/3 | 20.0 | 6.61 | 6.58 | 151.229 | 151.905 | 151.905 | 151.905 | 63.394 | 8.875 | 54.370 | 148.921 | 149.039 |
| 10000 | single | frozen_far | 3/3 | 17.0 | 5.37 | 5.33 | 186.296 | 187.650 | 187.650 | 187.650 | 18.013 | 0.719 | 17.135 | 182.898 | 183.840 |
| 10000 | single | frozen_no_far | 3/3 | 796.0 | 265.01 | 159.55 | 3.557 | 5.481 | 5.904 | 7.848 | 0.754 | 0.627 | 0.045 | 1.422 | 1.424 |
| 10000 | single | mixed | 3/3 | 25.0 | 8.31 | 8.26 | 120.253 | 121.027 | 121.122 | 121.122 | 13.929 | 0.844 | 12.936 | 117.234 | 117.499 |
| 25000 | multi | active_only | 3/3 | 7.0 | 2.20 | 2.20 | 454.027 | 455.160 | 455.160 | 455.160 | 265.849 | 104.236 | 158.870 | 450.348 | 451.855 |
| 25000 | multi | frozen_far | 3/3 | 7.0 | 2.13 | 2.13 | 469.781 | 470.301 | 470.301 | 470.301 | 88.776 | 0.503 | 87.819 | 462.867 | 463.422 |
| 25000 | multi | frozen_no_far | 3/3 | 772.0 | 257.12 | 152.24 | 3.428 | 5.792 | 6.287 | 6.929 | 0.872 | 0.672 | 0.097 | 1.424 | 1.426 |
| 25000 | multi | mixed | 3/3 | 10.0 | 3.33 | 3.32 | 300.514 | 300.929 | 300.929 | 300.929 | 73.050 | 6.181 | 67.044 | 295.973 | 296.395 |
| 25000 | single | active_only | 3/3 | 7.0 | 2.18 | 2.18 | 457.726 | 458.258 | 458.258 | 458.258 | 156.959 | 21.616 | 135.241 | 455.235 | 455.600 |
| 25000 | single | frozen_far | 3/3 | 7.0 | 2.30 | 2.19 | 455.424 | 456.986 | 456.986 | 456.986 | 51.764 | 0.489 | 50.555 | 419.824 | 452.308 |
| 25000 | single | frozen_no_far | 3/3 | 797.0 | 265.55 | 168.71 | 3.702 | 5.219 | 5.661 | 6.394 | 0.762 | 0.570 | 0.099 | 1.424 | 1.426 |
| 25000 | single | mixed | 3/3 | 11.0 | 3.39 | 3.37 | 294.714 | 296.508 | 296.508 | 296.508 | 50.205 | 2.261 | 47.404 | 291.058 | 292.124 |
| 50000 | multi | active_only | 3/3 | 5.0 | 1.09 | 1.03 | 903.624 | 968.106 | 968.106 | 968.106 | 579.788 | 232.651 | 338.463 | 896.925 | 901.735 |
| 50000 | multi | frozen_far | 3/3 | 5.0 | 1.07 | 1.06 | 937.202 | 940.109 | 940.109 | 940.109 | 185.702 | 0.535 | 184.519 | 981.554 | 1202.368 |
| 50000 | multi | frozen_no_far | 3/3 | 739.0 | 246.16 | 140.48 | 3.734 | 6.200 | 6.900 | 7.775 | 1.044 | 0.689 | 0.241 | 1.423 | 1.426 |
| 50000 | multi | mixed | 3/3 | 6.0 | 1.68 | 1.68 | 594.228 | 596.984 | 596.984 | 596.984 | 162.410 | 13.695 | 148.317 | 587.000 | 587.981 |
| 50000 | single | active_only | 3/3 | 5.0 | 1.11 | 1.10 | 910.484 | 911.206 | 911.206 | 911.206 | 449.536 | 61.004 | 390.732 | 899.352 | 909.030 |
| 50000 | single | frozen_far | 3/3 | 5.0 | 1.06 | 1.06 | 940.740 | 941.470 | 941.470 | 941.470 | 105.718 | 0.547 | 104.195 | 968.112 | 1104.485 |
| 50000 | single | frozen_no_far | 3/3 | 771.0 | 256.66 | 135.25 | 3.311 | 6.118 | 6.931 | 8.104 | 0.962 | 0.641 | 0.231 | 1.424 | 1.426 |
| 50000 | single | mixed | 3/3 | 6.0 | 1.67 | 1.66 | 600.013 | 601.052 | 601.052 | 601.052 | 100.989 | 3.209 | 95.636 | 593.999 | 596.318 |
| 100000 | multi | active_only | 2/3 | 5.0 | 0.56 | 0.56 | 1778.597 | 1799.678 | 1799.678 | 1799.678 | 1974.752 | 1366.162 | 608.427 | 1789.969 | 1844.764 |
| 100000 | multi | frozen_far | 0/3 | - | - | - | - | - | - | - | - | - | - | - | - |
| 100000 | multi | frozen_no_far | 3/3 | 732.0 | 243.74 | 94.66 | 3.661 | 8.077 | 8.902 | 16.453 | 1.182 | 0.637 | 0.488 | 1.424 | 1.426 |
| 100000 | multi | mixed | 3/3 | 5.0 | 0.85 | 0.84 | 1182.894 | 1184.996 | 1184.996 | 1184.996 | 310.680 | 25.229 | 284.891 | 1211.395 | 1368.430 |
| 100000 | single | active_only | 3/3 | 5.0 | 0.55 | 0.55 | 1814.499 | 1834.730 | 1834.730 | 1834.730 | 1520.518 | 655.205 | 870.133 | 1831.402 | 1913.516 |
| 100000 | single | frozen_far | 0/3 | - | - | - | - | - | - | - | - | - | - | - | - |
| 100000 | single | frozen_no_far | 3/3 | 709.0 | 236.17 | 105.32 | 3.434 | 8.034 | 8.893 | 10.969 | 1.244 | 0.640 | 0.500 | 1.424 | 1.426 |
| 100000 | single | mixed | 3/3 | 5.0 | 0.84 | 0.84 | 1188.661 | 1191.910 | 1191.910 | 1191.910 | 206.882 | 8.956 | 197.714 | 1245.624 | 1499.275 |

### Population, draw calls, rendered instances and memory

| Count | Archetype | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Static delta MB | Video delta MB |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | active_only | 10,000 | 0 | 0 | 20,000 | 0 | 0 | 20,000 | 9 | 42,280,000 | 197.0 | 35.2 |
| 10000 | multi | frozen_far | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 3 | 42,280,000 | 10.8 | 39.0 |
| 10000 | multi | frozen_no_far | 0 | 0 | 10,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| 10000 | multi | mixed | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 12 | 27,093,024 | 20.2 | 32.3 |
| 10000 | single | active_only | 10,000 | 0 | 0 | 10,000 | 0 | 0 | 10,000 | 3 | 42,240,000 | 65.0 | 29.6 |
| 10000 | single | frozen_far | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 42,240,000 | 8.2 | 32.3 |
| 10000 | single | frozen_no_far | 0 | 0 | 10,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| 10000 | single | mixed | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 4 | 27,067,392 | 10.6 | 28.9 |
| 25000 | multi | active_only | 25,000 | 0 | 0 | 50,000 | 0 | 0 | 50,000 | 9 | 105,700,000 | 481.8 | 68.2 |
| 25000 | multi | frozen_far | 0 | 25,000 | 0 | 0 | 2 | 50,000 | 50,000 | 3 | 105,700,000 | 17.3 | 52.5 |
| 25000 | multi | frozen_no_far | 0 | 0 | 25,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| 25000 | multi | mixed | 1,790 | 14,238 | 8,972 | 3,580 | 2 | 28,476 | 32,056 | 12 | 67,766,384 | 44.5 | 40.4 |
| 25000 | single | active_only | 25,000 | 0 | 0 | 25,000 | 0 | 0 | 25,000 | 3 | 105,600,000 | 155.8 | 35.1 |
| 25000 | single | frozen_far | 0 | 25,000 | 0 | 0 | 1 | 25,000 | 25,000 | 1 | 105,600,000 | 10.7 | 39.0 |
| 25000 | single | frozen_no_far | 0 | 0 | 25,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| 25000 | single | mixed | 1,790 | 14,238 | 8,972 | 1,790 | 1 | 14,238 | 16,028 | 4 | 67,702,272 | 17.4 | 32.3 |
| 50000 | multi | active_only | 50,000 | 0 | 0 | 100,000 | 0 | 0 | 100,000 | 9 | 211,400,000 | 959.1 | 112.2 |
| 50000 | multi | frozen_far | 0 | 50,000 | 0 | 0 | 2 | 100,000 | 100,000 | 3 | 211,400,000 | 29.3 | 79.5 |
| 50000 | multi | frozen_no_far | 0 | 0 | 50,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.1 | 25.5 |
| 50000 | multi | mixed | 3,523 | 28,308 | 18,169 | 7,046 | 2 | 56,616 | 63,662 | 12 | 134,581,468 | 82.6 | 56.7 |
| 50000 | single | active_only | 50,000 | 0 | 0 | 50,000 | 0 | 0 | 50,000 | 3 | 211,200,000 | 307.6 | 46.1 |
| 50000 | single | frozen_far | 0 | 50,000 | 0 | 0 | 1 | 50,000 | 50,000 | 1 | 211,200,000 | 16.7 | 52.5 |
| 50000 | single | frozen_no_far | 0 | 0 | 50,000 | 0 | 0 | 0 | 0 | 0 | 0 | 3.7 | 25.5 |
| 50000 | single | mixed | 3,523 | 28,308 | 18,169 | 3,523 | 1 | 28,308 | 31,831 | 4 | 134,454,144 | 29.8 | 39.0 |
| 100000 | multi | active_only | 100,000 | 0 | 0 | 200,000 | 0 | 0 | 200,000 | 9 | 422,800,000 | 1914.4 | 200.2 |
| 100000 | multi | frozen_far | - | - | - | - | - | - | - | - | - | - | - |
| 100000 | multi | frozen_no_far | 0 | 0 | 100,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.2 | 25.5 |
| 100000 | multi | mixed | 6,943 | 56,645 | 36,412 | 13,886 | 2 | 113,290 | 127,176 | 12 | 268,850,064 | 161.2 | 89.2 |
| 100000 | single | active_only | 100,000 | 0 | 0 | 100,000 | 0 | 0 | 100,000 | 3 | 422,400,000 | 609.7 | 68.1 |
| 100000 | single | frozen_far | - | - | - | - | - | - | - | - | - | - | - |
| 100000 | single | frozen_no_far | 0 | 0 | 100,000 | 0 | 0 | 0 | 0 | 0 | 0 | 3.6 | 25.5 |
| 100000 | single | mixed | 6,943 | 56,645 | 36,412 | 6,943 | 1 | 56,645 | 63,588 | 4 | 268,595,712 | 57.0 | 53.9 |

### Failed or partial runs

- 100000 / multi / active_only trial 1: exit=124 wall=251.4s
- 100000 / multi / frozen_far trial 1: exit=3221225501 wall=72.9s (missing [render-json] line)
- 100000 / multi / frozen_far trial 2: exit=3221225501 wall=29.1s (missing [render-json] line)
- 100000 / multi / frozen_far trial 3: exit=3221225501 wall=29.9s (missing [render-json] line)
- 100000 / single / frozen_far trial 1: exit=3221225501 wall=115.3s (missing [render-json] line)
- 100000 / single / frozen_far trial 2: exit=3221225501 wall=27.7s (missing [render-json] line)
- 100000 / single / frozen_far trial 3: exit=3221225501 wall=24.9s (missing [render-json] line)

## gl_compatibility (opengl3_angle)

- Adapter: `ANGLE (AMD, AMD Radeon (TM) R5 M330 (0x00006660) Direct3D11 vs_5_0 ps_5_0, D3D11-27.20.20903.8001)`; API: `OpenGL ES 3.0 (ANGLE 2.1.1 git hash: aaebda1c5a40)`
- Godot: `4.7.2-stable (official)`; OS: `Windows 10.0.19045`; CPU: `AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G`; logical cores: 2

### Frame timing and CPU/GPU

| Count | Archetype | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | active_only | 2/2 | 8.0 | 2.54 | 2.17 | 382.130 | 462.304 | 462.304 | 462.304 | 395.154 | 339.917 | 55.069 | unavailable | unavailable |
| 10000 | multi | frozen_far | 2/2 | 20.0 | 6.54 | 6.30 | 152.957 | 158.719 | 158.719 | 158.719 | 149.758 | 0.866 | 148.724 | unavailable | unavailable |
| 10000 | multi | frozen_no_far | 2/2 | 539.0 | 179.59 | 69.18 | 5.469 | 8.806 | 10.652 | 20.046 | 0.954 | 0.769 | 0.066 | unavailable | unavailable |
| 10000 | multi | mixed | 2/2 | 32.5 | 10.79 | 9.46 | 94.089 | 99.364 | 105.880 | 105.880 | 74.205 | 20.835 | 53.184 | unavailable | unavailable |
| 10000 | single | active_only | 2/2 | 18.5 | 6.07 | 4.58 | 161.846 | 223.969 | 223.969 | 223.969 | 163.639 | 104.905 | 58.578 | unavailable | unavailable |
| 10000 | single | frozen_far | 2/2 | 19.0 | 6.23 | 5.76 | 156.854 | 175.264 | 175.264 | 175.264 | 156.948 | 0.716 | 156.086 | unavailable | unavailable |
| 10000 | single | frozen_no_far | 2/2 | 631.0 | 210.10 | 112.68 | 4.653 | 6.521 | 7.660 | 11.691 | 0.830 | 0.689 | 0.053 | unavailable | unavailable |
| 10000 | single | mixed | 2/2 | 28.0 | 9.27 | 8.44 | 108.596 | 113.703 | 118.790 | 118.790 | 58.489 | 6.860 | 51.481 | unavailable | unavailable |

### Population, draw calls, rendered instances and memory

| Count | Archetype | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Static delta MB | Video delta MB |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | active_only | 10,000 | 0 | 0 | 20,000 | 0 | 0 | 20,000 | 30,000 | 42,280,000 | 196.9 | 0.3 |
| 10000 | multi | frozen_far | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 3 | 42,280,000 | 10.3 | 1.8 |
| 10000 | multi | frozen_no_far | 0 | 0 | 10,000 | 0 | 0 | 0 | 0 | 0 | 0 | 3.7 | 0.3 |
| 10000 | multi | mixed | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 2,079 | 27,093,024 | 19.9 | 1.0 |
| 10000 | single | active_only | 10,000 | 0 | 0 | 10,000 | 0 | 0 | 10,000 | 10,000 | 42,240,000 | 64.7 | 0.3 |
| 10000 | single | frozen_far | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 42,240,000 | 7.3 | 1.0 |
| 10000 | single | frozen_no_far | 0 | 0 | 10,000 | 0 | 0 | 0 | 0 | 0 | 0 | 3.4 | 0.3 |
| 10000 | single | mixed | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 27,067,392 | 9.9 | 0.6 |

## mobile (vulkan)

- Adapter: `AMD Radeon (TM) R5 M330`; API: `1.2.170`
- Godot: `4.7.2-stable (official)`; OS: `Windows 10.0.19045`; CPU: `AMD A9-9420 RADEON R5, 5 COMPUTE CORES 2C+3G`; logical cores: 2

### Frame timing and CPU/GPU

| Count | Archetype | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | active_only | 2/2 | 23.5 | 7.65 | 5.65 | 127.611 | 146.572 | 177.050 | 177.050 | 112.849 | 72.910 | 39.790 | 92.842 | 92.850 |
| 10000 | multi | frozen_far | 2/2 | 30.0 | 9.93 | 9.80 | 100.707 | 101.820 | 102.023 | 102.023 | 25.220 | 0.507 | 24.456 | 96.461 | 96.473 |
| 10000 | multi | frozen_no_far | 2/2 | 779.0 | 259.59 | 131.93 | 3.387 | 5.767 | 6.338 | 14.780 | 0.655 | 0.518 | 0.048 | 0.854 | 0.856 |
| 10000 | multi | mixed | 2/2 | 45.5 | 15.03 | 13.91 | 65.066 | 71.380 | 72.519 | 72.519 | 17.085 | 5.161 | 11.755 | 63.305 | 67.670 |
| 10000 | single | active_only | 2/2 | 32.0 | 10.53 | 10.00 | 94.862 | 95.561 | 100.192 | 100.192 | 39.032 | 13.512 | 25.414 | 92.507 | 92.531 |
| 10000 | single | frozen_far | 2/2 | 30.0 | 9.86 | 9.79 | 101.445 | 102.090 | 102.166 | 102.166 | 7.250 | 0.230 | 6.918 | 98.069 | 98.098 |
| 10000 | single | frozen_no_far | 2/2 | 975.5 | 325.13 | 240.85 | 3.047 | 3.422 | 4.078 | 4.529 | 0.352 | 0.287 | 0.020 | 0.855 | 0.856 |
| 10000 | single | mixed | 2/2 | 43.0 | 14.17 | 14.04 | 71.029 | 71.370 | 71.591 | 71.591 | 9.516 | 1.513 | 7.849 | 68.095 | 68.199 |
| 100000 | multi | frozen_far | 3/3 | 5.0 | 0.82 | 0.81 | 1223.416 | 1227.110 | 1227.110 | 1227.110 | 330.066 | 0.392 | 329.550 | 1224.957 | 1367.481 |
| 100000 | single | frozen_far | 3/3 | 5.0 | 0.85 | 0.83 | 1172.264 | 1198.810 | 1198.810 | 1198.810 | 165.623 | 0.370 | 165.104 | 1155.626 | 1184.895 |

### Population, draw calls, rendered instances and memory

| Count | Archetype | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Static delta MB | Video delta MB |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10000 | multi | active_only | 10,000 | 0 | 0 | 20,000 | 0 | 0 | 20,000 | 20,000 | 42,280,000 | 205.6 | 22.7 |
| 10000 | multi | frozen_far | 0 | 10,000 | 0 | 0 | 2 | 20,000 | 20,000 | 2 | 42,280,000 | 11.2 | 22.5 |
| 10000 | multi | frozen_no_far | 0 | 0 | 10,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.1 | 10.5 |
| 10000 | multi | mixed | 692 | 5,716 | 3,592 | 1,384 | 2 | 11,432 | 12,816 | 1,386 | 27,093,024 | 20.5 | 15.0 |
| 10000 | single | active_only | 10,000 | 0 | 0 | 10,000 | 0 | 0 | 10,000 | 10,000 | 42,240,000 | 67.7 | 15.7 |
| 10000 | single | frozen_far | 0 | 10,000 | 0 | 0 | 1 | 10,000 | 10,000 | 1 | 42,240,000 | 8.2 | 16.5 |
| 10000 | single | frozen_no_far | 0 | 0 | 10,000 | 0 | 0 | 0 | 0 | 0 | 0 | 4.1 | 10.5 |
| 10000 | single | mixed | 692 | 5,716 | 3,592 | 692 | 1 | 5,716 | 6,408 | 693 | 27,067,392 | 10.7 | 12.5 |
| 100000 | multi | frozen_far | 0 | 100,000 | 0 | 0 | 2 | 200,000 | 200,000 | 2 | 422,800,000 | 53.2 | 118.5 |
| 100000 | single | frozen_far | 0 | 100,000 | 0 | 0 | 1 | 100,000 | 100,000 | 1 | 422,400,000 | 29.2 | 64.5 |
