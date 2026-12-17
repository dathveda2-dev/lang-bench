# Programming Language Performance Benchmark Report (`kleapklop`)

- **Generated**: `2026-12-17T19:47:13`
- **Host**: `AMD Ryzen 7 PRO 5850U` (8C/16T Zen 3, Gentoo Linux)
- **Mode**: `full` | **PGO**: `True`

## Overall Geometric Mean vs Fastest C (`1.00x` = Parity with Fastest C, Lower is Faster)

| Rank | Target | GeoMean (Compute) | GeoMean (Memory) | GeoMean (Concurrency) | Cold-Start (`vs C`) | Overall GeoMean |
| ---: | :--- | ---: | ---: | ---: | ---: | ---: |
| 1 | `zig-unchained` | 0.07x | 0.00x | 0.49x | 0.84x | **0.04x** |
| 2 | `zig` | 1.06x | 1.21x | 0.92x | 0.87x | **1.05x** |
| 3 | `c-gcc` | 1.24x | 1.00x | 1.10x | 1.00x | **1.10x** |
| 4 | `c-clang` | 1.14x | 1.32x | 1.01x | 1.03x | **1.15x** |

## `cold-start` (Startup & CLI Latency)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 1.547 | 0.167 | 1.855 | 0.84x | 14.9 | 2.37 | 24.35% | 64.4 | OK |
| `zig` | 1.603 | 0.146 | 1.854 | 0.87x | 14.8 | 1.68 | 41.35% | 64.4 | OK |
| `c-gcc` | 1.833 | 0.159 | 2.098 | 1.00x | 14.8 | 0.79 | 37.78% | 64.5 | OK |
| `c-clang` | 1.880 | 0.202 | 2.206 | 1.03x | 14.9 | 0.93 | 36.61% | 64.5 | OK |

## `nbody` (CPU-Bound Compute & Math)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `c-clang` | 1688.990 | 53.403 | 1740.854 | 1.00x | 14.8 | 2.01 | 4.67% | 84.2 | OK |
| `zig` | 1728.846 | 38.413 | 1786.349 | 1.02x | 14.8 | 2.03 | 1.10% | 83.0 | OK |
| `zig-unchained` | 2451.577 | 12.601 | 2470.398 | 1.45x | 14.8 | 1.62 | 0.80% | 81.6 | OK |
| `c-gcc` | 2653.705 | 41.620 | 2806.756 | 1.57x | 14.8 | 2.15 | 3.68% | 82.8 | OK |

## `sieve` (CPU-Bound Compute & Math)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 0.479 | 0.078 | 0.562 | 0.00x | 40.3 | 1.13 | 1.72% | 86.2 | OK |
| `c-gcc` | 273.535 | 0.195 | 273.834 | 1.00x | 14.8 | 4.59 | 0.65% | 85.6 | OK |
| `c-clang` | 403.153 | 1.032 | 405.210 | 1.47x | 14.8 | 3.99 | 0.79% | 86.2 | OK |
| `zig` | 411.690 | 1.338 | 419.651 | 1.51x | 14.8 | 4.01 | 1.17% | 86.4 | OK |

## `matmul` (CPU-Bound Compute & Math)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 25.641 | 1.962 | 28.072 | 0.14x | 112.0 | 1.73 | 12.35% | 67.2 | OK |
| `zig` | 138.573 | 3.221 | 141.932 | 0.78x | 103.9 | 1.21 | 8.22% | 68.6 | OK |
| `c-clang` | 178.329 | 11.557 | 195.638 | 1.00x | 114.7 | 0.74 | 8.98% | 73.1 | OK |
| `c-gcc` | 216.729 | 4.566 | 239.601 | 1.22x | 106.1 | 0.65 | 8.55% | 83.1 | OK |

## `binary-trees` (Memory, Allocation & Data Structures)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 0.000 | 0.000 | 0.000 | 0.00x | 14.8 | 0.22 | 29.68% | 86.8 | OK |
| `c-gcc` | 953.258 | 6.994 | 964.745 | 1.00x | 129.3 | 3.16 | 1.32% | 86.0 | OK |
| `zig` | 1483.973 | 10.590 | 1527.905 | 1.56x | 224.0 | 2.33 | 1.05% | 86.8 | OK |
| `c-clang` | 2014.684 | 25.109 | 2037.337 | 2.11x | 129.3 | 2.54 | 1.55% | 86.6 | OK |

## `json-parse` (Memory, Allocation & Data Structures)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 33.394 | 0.267 | 33.557 | 0.48x | 99.9 | 2.43 | 1.12% | 86.4 | OK |
| `c-gcc` | 69.224 | 0.359 | 69.568 | 1.00x | 115.3 | 3.22 | 1.37% | 86.6 | OK |
| `c-clang` | 69.515 | 0.491 | 70.009 | 1.00x | 115.1 | 3.50 | 1.30% | 86.6 | OK |
| `zig` | 73.238 | 0.991 | 73.589 | 1.06x | 99.9 | 3.62 | 1.09% | 86.6 | OK |

## `hashmap-churn` (Memory, Allocation & Data Structures)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 79.826 | 0.352 | 80.318 | 0.21x | 14.8 | 0.69 | 26.93% | 83.1 | OK |
| `c-gcc` | 380.873 | 26.080 | 465.225 | 1.00x | 34.3 | 0.92 | 47.52% | 84.4 | OK |
| `zig` | 404.828 | 12.521 | 421.299 | 1.06x | 19.7 | 0.71 | 47.85% | 82.4 | OK |
| `c-clang` | 417.062 | 8.041 | 457.769 | 1.10x | 33.9 | 0.84 | 47.82% | 83.0 | OK |

## `mandelbrot-mt` (Concurrency & Parallelism)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `zig-unchained` | 71.658 | 0.870 | 72.225 | 0.24x | 39.5 | 1.75 | 2.72% | 67.8 | OK |
| `zig` | 256.092 | 1.786 | 257.511 | 0.84x | 37.7 | 1.50 | 4.08% | 70.9 | OK |
| `c-clang` | 303.689 | 12.564 | 357.860 | 1.00x | 33.9 | 1.25 | 3.72% | 72.1 | OK |
| `c-gcc` | 369.054 | 3.142 | 371.644 | 1.22x | 32.5 | 1.76 | 2.50% | 79.1 | OK |

## `http-echo` (Concurrency & Parallelism)

| Target | Tier Conns | RPS | vs C | P50 (µs) | P95 (µs) | P99 (µs) | Peak RSS (MB) | Temp (°C) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `c-gcc` | 512 | 291,588.7 | 0.84x | 1742 | 1840 | 1925 | 253.6 | 65.8 |
| `c-gcc` | 2048 | 245,653.2 | 1.00x | 8292 | 8889 | 9313 | 253.6 | 65.8 |
| `zig` | 512 | 291,212.9 | 0.84x | 1744 | 1852 | 1939 | 198.7 | 66.5 |
| `zig` | 2048 | 244,808.7 | 1.00x | 8325 | 8919 | 9367 | 198.7 | 66.5 |
| `c-clang` | 512 | 290,023.9 | 0.85x | 1749 | 1866 | 1938 | 253.2 | 66.2 |
| `c-clang` | 2048 | 242,355.0 | 1.01x | 8368 | 9197 | 9563 | 253.2 | 66.2 |
| `zig-unchained` | 512 | 288,000.2 | 0.85x | 1761 | 1865 | 1944 | 200.7 | 66.8 |
| `zig-unchained` | 2048 | 242,084.2 | 1.01x | 8398 | 9060 | 9432 | 200.7 | 66.8 |

