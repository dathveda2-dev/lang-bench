# Programming Language Performance Benchmark Report (`kleapklop`)

- **Generated**: `2026-12-17T19:49:07`
- **Host**: `AMD Ryzen 7 PRO 5850U` (8C/16T Zen 3, Gentoo Linux)
- **Mode**: `full` | **PGO**: `True`

## Overall Geometric Mean vs Fastest C (`1.00x` = Parity with Fastest C, Lower is Faster)

| Rank | Target | GeoMean (Compute) | GeoMean (Memory) | GeoMean (Concurrency) | Cold-Start (`vs C`) | Overall GeoMean |
| ---: | :--- | ---: | ---: | ---: | ---: | ---: |
| 1 | `c-clang` | 1.00x | — | — | — | **1.00x** |
| 2 | `zig` | 1.03x | — | — | — | **1.03x** |
| 3 | `zig-unchained` | 1.05x | — | — | — | **1.05x** |

## `nbody` (CPU-Bound Compute & Math)

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % | Temp (°C) | Status |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `c-clang` | 1661.299 | 11.505 | 1677.336 | 1.00x | 14.8 | — | — | 84.9 | OK |
| `zig` | 1717.357 | 45.177 | 1752.274 | 1.03x | 14.8 | — | — | 83.8 | OK |
| `zig-unchained` | 1741.415 | 38.477 | 1777.299 | 1.05x | 14.8 | — | — | 83.5 | OK |

