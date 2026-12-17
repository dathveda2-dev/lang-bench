# Extensive Benchmark Findings & Hardware-PMU Analysis (`kleapklop`)

This document analyzes the complete **108-benchmark dataset** collected on **2026-12-17** (`results/20261217-192122/`) across **12 compiler/runtime targets** and **9 workloads** on an **AMD Ryzen 7 PRO 5850U** (8C/16T Zen 3, 32 KiB L1d / 512 KiB L2 per core, 16 MiB shared L3, Gentoo Linux `7.3.5-cachyos-r1`).

All timings were collected after confirming:
- **108/108 exact checksum parity** across all targets and workloads.
- **0.04% A/A system noise drift** (`c-gcc` `nbody` Run A `2704.050 ms` vs. Run B `2705.062 ms`).
- **16/16 anti-DCE & Zen 3 SIMD assembly checks** (`objdump` + `perf stat` ~10× instruction scaling).
- **Zero thermal throttling anomalies** (`k10temp` tracked on every run, 4s cooldowns between multi-core workloads, steady-state temps 66–87°C under sustained Zen 3 boost).

---

## 1. Macro Findings: Five Biggest Surprises in the Data

### Surprise 1: Zig `0.17.1` Took #1 Overall (`1.06x`), Beating Both GCC and Clang on Geometric Mean
Zig `0.17.1` (`.optimize = .fast`, `.cpu_model = .native`, `.lto = .full`, `.single_threaded = true` on ST workloads) finished **first overall** (`1.06x` vs fastest C, ahead of `c-gcc` `1.07x` and `c-clang` `1.16x`). Why?
- **No single weakness**: It took **#1** in `cold-start` (`1.661 ms` — 2.5 KiB static ELF with zero dynamic linker overhead!), **#1** in `matmul` (`125.60 ms` = **136.8 GFLOPS**), **#1** in `mandelbrot-mt` (`245.34 ms`), **#3** in `nbody` (`1722.7 ms`, 1.10% cache misses), and **#3** in `hashmap-churn` (`399.9 ms` at only **19.7 MB RSS**).
- While GCC beat LLVM on `sieve` and Clang beat GCC on `nbody`, Zig paired LLVM 20+ vectorization with zero-libc static binaries and explicit control over single-threaded builds and register-blocked `6×8` `@Vector(4, f64)` micro-kernels.

### Surprise 2: GCC 16 vs. Clang/LLVM 23 Split Cleanly by Workload Class
On the **exact same C and C++ source code**, GCC 16 (with 2-pass PGO) and Clang 23 (Full LTO + `ld.lld`) traded massive blowouts:
- **`nbody` (50M steps, AVX2+FMA `vrsqrtps` + 2 NR steps)**: LLVM crushed GCC by **58%** (`c-clang` `1672 ms`, `cpp-clang` `1716 ms`, `zig` `1723 ms`, `rust` `1735 ms` vs. `c-gcc` `2646 ms`, `cpp-gcc` `2698 ms`). Look at `tools/verify_anti_dce.py`: Clang emitted **538M instructions** vs GCC's **916M instructions** for 2M steps — LLVM kept the 12-lane pair arrays in YMM registers across the entire inner loop instead of spilling/reloading through the stack!
- **`sieve` ($10^9$ primes, 32 KiB L1d bit-packed)**: GCC 16 + 2-pass PGO crushed LLVM by **45–54%** (`cpp-gcc` `278.2 ms`, `c-gcc` `278.9 ms` at **4.59 IPC** vs `rust` `403.9 ms`, `cpp-clang` `404.7 ms`, `zig` `407.7 ms`, `c-clang` `429.2 ms` at ~4.00 IPC). GCC scheduled the 4×-unrolled bit-marking loop with superior address-generation/store-forwarding pipelining and PGO branch layout, hitting **4.59 instructions per cycle** on Zen 3's 6-wide execution engine!
- **`binary-trees` (depth 21, custom bump arena)**: `c-gcc` (`948.1 ms`, 3.14 IPC) ran **2.23× faster** than `c-clang` (`2118.1 ms`, 2.42 IPC) on identical recursive tree allocation/check code due to GCC's aggressive recursive inlining and tail/sibling optimization under PGO.

### Surprise 3: Go `1.27.3` + `GOEXPERIMENT=greenteagc,simd` Entered True Systems-Language Territory (`1.21x` Overall!)
Historically Go trailed C/Rust by 2–4× on SIMD compute and memory benchmarks. With Go 1.27's `GOAMD64=v3`, **`simd/archsimd`** (direct AVX2 `Float64x4` / `Uint8x32` / `Uint8x16` hardware vector registers), and **`GreenTeaGC`**, Go ranked **#5 overall (`1.21x`)** — right beside Rust (`1.22x`) and ahead of `cpp-clang` (`1.26x`):
- **`matmul`**: **`139.86 ms`** (beat `c-clang`, `c-gcc`, `cpp-gcc`, `cpp-clang`!) with **2.52 IPC**.
- **`sieve`**: **`367.18 ms`** (beat Rust, Zig, and Clang!).
- **`binary-trees`**: **`1126.45 ms`** (#2 overall behind only `c-gcc`!) using pointer-free `int32` `noscan` arena slices.
- **`http-echo`**: **`253.7k` / `222.9k` req/s** at **32.2 MB RSS** (8× less memory than C/C++!).
- **Critical Real-World Trap Solved**: Calling `simd/archsimd` 256-bit YMM operations before returning to SSE scalar Go runtime code caused a **137× AVX-SSE transition stall** until `archsimd.ClearAVXUpperBits()` (`VZEROUPPER`) was emitted after hot vector loops!

### Surprise 4: Oracle GraalVM 25 Narrowed the "Java Tax" to Almost Zero in Steady State — and AOT Eliminated Startup
- **`java-jit` (Enterprise Graal JIT + THP + ParallelGC/ZGC)**:
  - **Tied `c-gcc` on `hashmap-churn`**: `368.77 ms` vs `368.13 ms` (**`1.00x`**!) using a custom 8-way SWAR SwissTable over primitive arrays (`VarHandle LONG_LE`).
  - **1.40 GB/s on 100 MB `json-parse`**: `74.73 ms` (`1.09x` of C), beating Go (`107.4 ms`) and matching Rust (`74.4 ms`).
  - **Cost**: `65.4 ms` cold-start (`34.15x` of C even with JAR-backed AppCDS) and `~4.2 GB` RSS due to `-Xms4g -Xmx4g -XX:+AlwaysPreTouch`.
- **`java-aot` (`native-image -O3 -march=native` + full 2-pass `--pgo`)**:
  - Slashed cold-start **19.4×** (`65.4 ms → 3.38 ms`) and RSS by **20–190×** (`4.2 GB → 14.9–321 MB`).
  - Beat `c-gcc` on both `nbody` (`1912.8 ms` vs `2646.1 ms`) and `matmul` (`159.6 ms` @ **3.03 IPC** vs `188.3 ms`) with `jdk.incubator.vector` compiled natively to AVX2+FMA!

### Surprise 5: LuaJIT 2.1 FFI & Deno 2.9 Dominated the Dynamic/Scripting Tier
- **`luajit` 2.1 FFI**: `3.29 ms` cold-start (faster than `java-aot`!), **`251.5k` req/s @ 27.7 MB RSS** on `http-echo` (the **lowest memory footprint of all 12 HTTP servers** while matching Go and beating Java/Deno/Node!), and `264.1 ms` on 100 MB JSON (2.5× faster than V8).
- **`deno` 2.9.8 vs `node` v26.13.1**: Deno beat Node on **8 out of 9 workloads** — 35% faster cold-start (`20.4 ms` vs `31.4 ms`), 15% faster `sieve`, 10% faster `json-parse`/`hashmap-churn`, and **2.0× faster `http-echo`** (`241.5k` vs `119.2k` req/s @ 512 conns; `208.3k` vs `111.5k` req/s @ 2048 conns) with **3× lower RSS** (`545 MB` vs `1531 MB`) and **3.4× lower P99 tail latency** (`10.6 ms` vs `36.1 ms`) thanks to multi-worker `Deno.serve({ reusePort: true })` bypassing Node `cluster`'s primary-process socket distribution bottleneck.

---

## 2. Per-Workload Deep Dive

### 2.1 `cold-start` (Startup & CLI Latency — 100 Spawns, `taskset -c 2`)
*Workload: Spawn process, parse CLI integer `42`, compute 32-bit FNV-1a over 10,000 generated bytes, print `CHECKSUM=a58af31d`, exit.*

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| `zig` | **1.661** | 0.216 | 1.913 | **0.87x** | 14.8 | 1.69 |
| `c-clang` | 1.915 | 0.192 | 2.229 | 1.00x | 14.8 | 0.77 |
| `cpp-gcc` | 1.923 | 0.191 | 2.303 | 1.00x | 14.8 | 0.85 |
| `cpp-clang` | 1.929 | 0.196 | 2.287 | 1.01x | 14.8 | 0.95 |
| `c-gcc` | 1.930 | 0.172 | 2.172 | 1.01x | 14.8 | 0.62 |
| `rust` | 2.108 | 0.231 | 2.472 | 1.10x | 14.8 | 1.06 |
| `go` | 2.510 | 0.247 | 2.830 | 1.31x | 14.9 | 0.91 |
| `luajit` | 3.292 | 0.188 | 3.674 | 1.72x | 14.9 | 2.54 |
| `java-aot` | 3.376 | 0.409 | 4.247 | 1.76x | 14.9 | 0.96 |
| `deno` | 20.440 | 0.807 | 22.612 | 10.67x | 36.1 | 1.80 |
| `node` | 31.443 | 1.533 | 33.845 | 16.42x | 56.9 | 1.72 |
| `java-jit` | 65.400 | 1.040 | 68.150 | 34.15x | 65.5 | 1.10 |

**Analysis**:
- Zig's static zero-libc binary (`2.5 KiB` ELF) bypasses `ld-linux-x86-64.so` dynamic symbol resolution entirely, saving ~260 µs per spawn vs dynamically linked C/C++/Rust binaries.
- LuaJIT (`-joff`, skipping JIT init for tiny scripts) starts in `3.29 ms` — 6× faster than Deno, 9.5× faster than Node, and 20× faster than HotSpot JVM (even with AppCDS + `-XX:TieredStopAtLevel=1 -XX:+UseSerialGC`).
- GraalVM `native-image --gc=serial` brings Java down to `3.38 ms`, completely viable for serverless/CLI tools.

---

### 2.2 `nbody` (CPU-Bound Compute & Math — $5 \times 10^7$ Steps, `taskset -c 2`)
*Checksum: `-0.169075164 -0.169059907` (12/12 exact match).*

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `c-clang` | **1672.1** | 2.5 | 1678.7 | **1.00x** | 14.8 | 1.66 | 4.62% |
| `cpp-clang` | 1716.0 | 4.4 | 1725.0 | 1.03x | 14.8 | 2.01 | 8.78% |
| `zig` | 1722.7 | 9.2 | 1742.2 | 1.03x | 14.9 | 2.04 | 1.10% |
| `rust` | 1735.0 | 9.9 | 1753.1 | 1.04x | 14.9 | 2.15 | 8.48% |
| `java-aot` | 1912.8 | 27.9 | 1947.6 | 1.14x | 22.1 | 1.76 | 11.68% |
| `java-jit` | 1977.4 | 18.3 | 2234.1 | 1.18x | 4242.3 | 1.87 | 17.01% |
| `c-gcc` | 2646.1 | 4.1 | 2655.4 | 1.58x | 14.8 | 2.15 | 4.31% |
| `cpp-gcc` | 2697.6 | 33.6 | 2740.3 | 1.61x | 14.9 | 2.15 | 9.08% |
| `go` | 2821.2 | 13.6 | 2845.1 | 1.69x | 14.9 | 2.35 | 10.83% |
| `luajit` | 2835.2 | 7.0 | 2851.7 | 1.70x | 14.8 | 2.42 | 13.03% |
| `node` | 3738.4 | 43.7 | 3778.6 | 2.24x | 61.1 | 2.56 | 16.81% |
| `deno` | 3786.1 | 13.4 | 3807.6 | 2.26x | 41.2 | 2.57 | 15.54% |

**Analysis**:
- Pure latency-bound FP loop: all 4 LLVM-backed languages (`c-clang`, `cpp-clang`, `zig`, `rust`) cluster tightly within 3.7% (`1672–1735 ms`) using `vrsqrtps` + 2 FMA Newton-Raphson refinement steps over 3×256-bit YMM vectors.
- Both GraalVM Java targets (`java-aot` `1913 ms`, `java-jit` `1977 ms`) beat `c-gcc` (`2646 ms`) using `jdk.incubator.vector.DoubleVector` (`SPECIES_256`) + `VectorShuffle` keeping planets 1..4 resident in YMM registers!
- LuaJIT (`2835 ms`) executes pure scalar SSE2 math at **2.42 IPC**, essentially tying Go (`2821 ms`) and beating V8 (`3738–3786 ms`) by 32%.

---

### 2.3 `sieve` (CPU-Bound Integer & L1 Cache — $N = 10^9$, `taskset -c 2`)
*Checksum: `50847534:999999937` (12/12 exact match).*

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `cpp-gcc` | **278.2** | 0.3 | 278.5 | **1.00x** | 14.9 | **4.55** | 1.80% |
| `c-gcc` | 278.9 | 1.3 | 279.5 | 1.00x | 14.8 | **4.59** | 1.66% |
| `go` | 367.2 | 0.6 | 367.6 | 1.32x | 14.9 | 4.16 | 3.21% |
| `rust` | 403.9 | 1.1 | 405.4 | 1.45x | 14.9 | 3.95 | 5.82% |
| `cpp-clang` | 404.7 | 0.3 | 405.3 | 1.45x | 14.9 | 4.04 | 4.79% |
| `zig` | 407.7 | 0.6 | 412.4 | 1.46x | 14.9 | 3.99 | 3.89% |
| `c-clang` | 429.2 | 2.1 | 444.2 | 1.54x | 14.9 | 4.00 | 0.99% |
| `java-aot` | 500.2 | 1.4 | 502.0 | 1.79x | 22.0 | 4.59 | 3.29% |
| `java-jit` | 547.2 | 5.3 | 631.9 | 1.96x | 4221.6 | 3.81 | 17.13% |
| `deno` | 563.2 | 3.0 | 565.8 | 2.02x | 41.7 | **5.20** | 5.68% |
| `node` | 645.0 | 143.8 | 934.8 | 2.31x | 62.6 | 4.92 | 7.39% |
| `luajit` | 648.8 | 1.3 | 650.6 | 2.33x | 14.9 | 3.78 | 2.66% |

**Analysis**:
- Because the 32 KiB segment fits 100% inside Zen 3's L1 data cache (cache miss rate ~1–4%), this benchmark saturates the front-end decode/ALU width (**4.0–5.2 IPC!**).
- GCC 16 + 2-pass PGO (`278 ms`, 4.59 IPC) generated tighter bit-shift + `bts`/`or` unrolled marking loops than LLVM (`404–429 ms`), and Go 1.27's bounds-check-eliminated 4×-unrolled loop (`367 ms`, 4.16 IPC) beat every LLVM-backed language!
- Notice Deno hitting **5.20 IPC** (higher instruction count due to SWAR 32-bit popcount vs native `POPCNT`, yet saturating Zen 3's integer ALUs cleanly to finish in `563 ms`).

---

### 2.4 `matmul` (Multi-Core Dense FP64 — $2048 \times 2048$, 16 Threads, `taskset -c 0-15`)
*Total work: $2 \times 2048^3 = 17.18$ GFLOPs per iteration. Checksum: `8.000000 6172.654534` (12/12 exact match).*

| Target | Median (ms) | Effective GFLOPS | IQR (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `zig` | **125.6** | **136.8** | 4.3 | **0.76x** | 103.9 | 1.43 | 9.43% |
| `rust` | 131.6 | 130.6 | **0.3** | 0.80x | 98.7 | 1.22 | 10.09% |
| `go` | 139.9 | 122.8 | 2.2 | 0.85x | 132.5 | 2.52 | 9.55% |
| `java-aot` | 159.6 | 107.6 | 2.9 | 0.97x | 166.0 | **3.03** | 10.37% |
| `c-clang` | 165.2 | 104.0 | 11.9 | 1.00x | 114.7 | 0.72 | 9.12% |
| `cpp-gcc` | 182.5 | 94.2 | 19.4 | 1.10x | 108.1 | 0.70 | 9.72% |
| `c-gcc` | 188.3 | 91.2 | 6.9 | 1.14x | 106.2 | 0.75 | 9.00% |
| `cpp-clang` | 190.4 | 90.2 | 14.2 | 1.15x | 115.7 | 0.75 | 7.62% |
| `java-jit` | 204.7 | 83.9 | 21.0 | 1.24x | 4362.6 | 0.69 | 29.03% |
| `luajit` | 1322.4 | 13.0 | 65.5 | 8.01x | 98.2 | 1.76 | 50.50% |
| `deno` | 3005.5 | 5.7 | 139.6 | 18.20x | 317.6 | 2.79 | 40.47% |
| `node` | 3296.1 | 5.2 | 38.1 | 19.96x | 353.7 | 2.87 | 35.47% |

**Analysis**:
- **Why Zig (`125.6 ms`), Rust (`131.6 ms`), Go (`139.9 ms`), and `java-aot` (`159.6 ms`) ALL beat C/C++ OpenMP (`165–190 ms`)**:
  Look at the **IPC** column! OpenMP C/C++ showed **0.70–0.75 IPC** because all 16 threads redundantly packed `Bpack` and hit `#pragma omp barrier` on every `(jc, pc)` tile iteration (`8 × 8 = 64` global thread barriers per matmul!). By contrast:
  - **Zig** used a **zero-barrier persistent row-partitioned thread pool** with L1d-hot 16 KiB packed B strips and a **`6×8` AVX2+FMA register micro-kernel** (12 YMM accumulators out of 16 YMM registers!), hitting **136.8 GFLOPS**!
  - **Go** used **disjoint column-panel parallelization** (zero barriers, zero redundant B packing) + `4×8` `archsimd.Float64x4.MulAdd` (**2.52 IPC**, 122.8 GFLOPS)!
  - **Rust** packed B once per `(jc, pc)` step on the master thread and fanned out via `rayon::par_chunks_mut` (**130.6 GFLOPS**, **0.287 ms IQR**!).
- **Why JS/LuaJIT lag by 8–20×**: Neither V8 nor LuaJIT exposes 256-bit AVX2+FMA vector intrinsics to JS/Lua code, so they are capped at scalar SSE2 throughput (~4–8× lower peak FLOPS) plus higher L1/L2 miss rates (`35–50%`).

---

### 2.5 `binary-trees` (Memory Allocation & GC — Depth 21, `taskset -c 2`)
*Checksum: `613766494` (12/12 exact match).*

| Target | Median (ms) | IQR (ms) | P95 (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `c-gcc` | **948.1** | 16.7 | 981.4 | **1.00x** | 129.4 | 3.14 | 1.27% |
| `go` | 1126.5 | 8.9 | 1135.6 | 1.19x | 276.7 | 3.76 | 1.24% |
| `zig` | 1597.2 | 9.8 | 1610.5 | 1.68x | 224.0 | 2.25 | 1.06% |
| `cpp-gcc` | 2088.2 | 6.9 | 2090.7 | 2.20x | 131.4 | **4.26** | 1.41% |
| `c-clang` | 2118.1 | 39.6 | 2163.4 | 2.23x | 129.4 | 2.42 | 1.50% |
| `java-aot` | 2118.4 | 88.8 | 2188.2 | 2.23x | 2932.0 | 3.12 | 2.45% |
| `java-jit` | 2450.4 | 20.5 | 2550.0 | 2.58x | 4216.0 | 2.53 | 5.14% |
| `rust` | 2504.6 | 65.4 | 2669.7 | 2.64x | 129.8 | 2.41 | 6.07% |
| `cpp-clang` | 3069.7 | 38.9 | 3109.2 | 3.24x | 130.3 | 3.60 | 1.57% |
| `deno` | 9409.3 | 205.7 | 9477.2 | 9.92x | 1572.4 | 2.36 | 10.87% |
| `node` | 9947.5 | 38.7 | 10045.1 | 10.49x | 1589.2 | 2.54 | 11.56% |
| `luajit` | 20781.9 | 14.7 | 20886.7 | 21.92x | 301.6 | 3.04 | 6.11% |

**Analysis**:
- **Arena allocation vs. Tracing GC**:
  - `c-gcc` (`948 ms`, 129 MB RSS) and `go` (`1126 ms`, pointer-free `int32` `noscan` arena) completely eliminate allocator & GC tracing overhead.
  - **Impressive JVM TLAB result**: `java-aot` (`2118 ms`) and `java-jit` (`2450 ms`) allocated **real heap `Node` objects** (no arena bypass!) and STILL matched `c-clang` (`2118 ms`) and beat `rust` `bumpalo` (`2505 ms`) and `cpp-clang` `std::pmr::monotonic_buffer_resource` (`3070 ms`)! HotSpot/SubstrateVM bump-pointer TLAB allocation + ParallelGC/G1 young-gen scavenging is astonishingly fast — at the cost of `2.9–4.2 GB` RSS vs `130 MB` for C/Rust arenas.
  - **LuaJIT's Achilles heel**: Recursive functions (`make_tree` / `check_tree`) abort LuaJIT trace compilation (`NYI: recursion`), causing LuaJIT to fall back to its assembly interpreter (`20.8 s`) despite using an FFI flat struct array!

---

### 2.6 `json-parse` (100 MB Full RFC-8259 NDJSON — `taskset -c 2`)
*Input: `104,857,690` bytes, varied key orders, backslash-escaped strings, nested `meta` objects, arrays. Checksum: `34243:342619900:8755549` (12/12 exact match).*

| Target | Median (ms) | Throughput (MB/s) | IQR (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `cpp-gcc` | **66.02** | **1,588** | 0.66 | **0.96x** | 115.3 | 3.10 | 1.62% |
| `c-gcc` | 68.77 | 1,525 | 0.19 | 1.00x | 115.3 | 3.28 | 1.39% |
| `c-clang` | 69.29 | 1,513 | 0.15 | 1.01x | 113.0 | 3.57 | 1.29% |
| `cpp-clang` | 71.07 | 1,475 | 0.38 | 1.03x | 113.1 | 3.45 | 1.28% |
| `zig` | 72.16 | 1,453 | 0.20 | 1.05x | **100.0** | 3.73 | 1.07% |
| `rust` | 74.43 | 1,409 | 0.30 | 1.08x | 114.3 | 3.46 | 1.29% |
| `java-jit` | 74.73 | 1,403 | 69.82 | 1.09x | 4336.2 | 3.07 | 17.45% |
| `java-aot` | 90.10 | 1,164 | **0.13** | 1.31x | 321.5 | 3.57 | 1.81% |
| `go` | 107.44 | 976 | 0.28 | 1.56x | 204.4 | **4.06** | **0.88%** |
| `luajit` | 264.13 | 397 | 0.16 | 3.84x | 203.8 | 3.08 | 5.52% |
| `deno` | 601.50 | 174 | 11.69 | 8.75x | 229.5 | 3.17 | 7.96% |
| `node` | 663.96 | 158 | 4.97 | 9.65x | 253.5 | 2.97 | 7.70% |

**Analysis**:
- All 6 native AVX2/SWAR zero-copy parsers (`cpp-gcc`, `c-gcc`, `c-clang`, `cpp-clang`, `zig`, `rust`) plus **`java-jit` SWAR `VarHandle LONG_LE`** achieved **1.40–1.59 GB/s** on a single core with ~1% cache misses!
- **Key lesson**: Eliminating per-line heap object & `String` allocations turns JSON parsing from a ~160 MB/s GC-bound task (V8 `JSON.parse`: `601–664 ms`) into a **1.5 GB/s** L1-streaming SIMD scan — a **10× speedup** purely from zero-copy architecture!
- LuaJIT's FFI byte-slice streaming parser (`397 MB/s`) beat V8's C++ `JSON.parse` by **2.3–2.5×** because it avoids allocating 750,000 JS objects!

---

### 2.7 `hashmap-churn` ($10^7$ Ops, L3-Exceeding Working Set — `taskset -c 2`)
*5M `u64 -> u32` ops (524k keyspace) + 5M `short-string -> u32` ops (262k keyspace), 50% insert / 25% lookup / 25% delete. Checksum: `67ffc16c` (12/12 exact match).*

| Target | Median (ms) | Ops/sec (M) | IQR (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `c-gcc` | **368.1** | **27.2M** | 8.3 | **1.00x** | 34.2 | 0.94 | 47.68% |
| `java-jit` | 368.8 | 27.1M | 7.2 | **1.00x** | 4242.8 | **1.38** | **36.87%** |
| `zig` | 399.9 | 25.0M | 16.0 | 1.09x | **19.7** | 0.73 | 48.05% |
| `c-clang` | 401.6 | 24.9M | 3.8 | 1.09x | 33.9 | 0.91 | 47.32% |
| `java-aot` | 404.5 | 24.7M | **1.4** | 1.10x | 207.3 | 1.33 | 48.79% |
| `go` | 415.5 | 24.1M | 9.9 | 1.13x | 62.4 | 0.97 | 47.45% |
| `cpp-gcc` | 476.4 | 21.0M | 5.4 | 1.29x | 44.2 | 0.74 | 47.35% |
| `cpp-clang` | 501.3 | 19.9M | 11.1 | 1.36x | 40.1 | 0.72 | 47.45% |
| `rust` | 600.1 | 16.7M | 5.6 | 1.63x | 41.3 | 0.54 | 53.95% |
| `deno` | 2878.4 | 3.5M | 74.6 | 7.82x | 599.4 | 0.43 | 38.69% |
| `luajit` | 3051.0 | 3.3M | 25.8 | 8.29x | 69.8 | 0.73 | 26.39% |
| `node` | 3143.1 | 3.2M | 77.3 | 8.54x | 617.1 | 0.43 | 36.94% |

**Analysis**:
- Look at **`Cache Miss %`: 47–54%** and **IPC: 0.54–1.38**! This workload is genuinely DRAM/L3 latency-bound.
- **`c-gcc` (`368.1 ms`)** and **`java-jit` (`368.8 ms`)** tied for #1 at **27.2 million ops/sec**! Java's custom 8-way SWAR SwissTable + flat `byte[]` string arena benefited from `-XX:+UseTransparentHugePages` (2 MiB huge pages slashing TLB misses on random probes → `36.87%` cache miss rate!).
- **Why Rust `FxHashMap` (`600.1 ms`, 53.95% cache miss) trailed custom SwissTables (`368–415 ms`)**: `hashbrown`'s `FxHashMap` handles generic `Drop`, full tombstone rehash bookkeeping, and 24-byte `(&str, u32)` fat-pointer slots, whereas the custom SwissTables packed `16-byte` / flat-offset slots and skipped unnecessary rehash churn.
- **Zig's `19.7 MB` RSS** was the leanest of all 12 targets while maintaining 25M ops/sec.

---

### 2.8 `mandelbrot-mt` ($16000 \times 16000$ = 256M Pixels, 16 Threads, `taskset -c 0-15`)
*Dual-oracle bit-exact PBM FNV-1a checksum: `06a0d252` (FMA-contracted) / `679553d2` (IEEE-754 non-FMA), 12/12 verified.*

| Target | Median (ms) | MPixels/s | IQR (ms) | vs C | Peak RSS (MB) | IPC | Cache Miss % |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `zig` | **245.3** | **1,043** | 2.9 | **0.85x** | 39.5 | 1.48 | **1.87%** |
| `rust` | 257.6 | 994 | 0.9 | 0.89x | 32.9 | 2.06 | 3.38% |
| `go` | 264.5 | 968 | 1.2 | 0.92x | 42.3 | 2.33 | 2.55% |
| `cpp-clang` | 269.6 | 950 | 4.5 | 0.94x | 35.2 | 1.29 | 2.48% |
| `cpp-gcc` | 271.4 | 943 | 2.1 | 0.94x | 34.5 | 1.76 | 2.55% |
| `c-gcc` | 288.1 | 889 | 43.9 | 1.00x | **32.0** | 1.76 | 2.79% |
| `c-clang` | 289.1 | 885 | **0.7** | 1.00x | 33.8 | 1.25 | 2.42% |
| `java-aot` | 393.6 | 650 | 47.0 | 1.37x | 63.2 | **2.57** | 3.26% |
| `java-jit` | 422.5 | 606 | 16.7 | 1.47x | 4396.1 | 0.81 | 38.94% |
| `deno` | 1824.1 | 140 | 16.7 | 6.33x | 252.6 | 1.45 | 14.18% |
| `node` | 1903.4 | 134 | 35.3 | 6.61x | 286.8 | 1.52 | 18.87% |
| `luajit` | 2519.0 | 102 | 73.3 | 8.74x | 33.2 | 1.72 | 5.53% |

**Analysis**:
- **Zig (`245.3 ms` = 1.04 billion pixels/sec!)**, **Rust (`257.6 ms`)**, and **Go (`264.5 ms`)** all beat OpenMP C/C++ (`270–289 ms`) via lightweight persistent thread pools + atomic 16-row dynamic work-stealing + 8-pixel AVX2+FMA vectorization.
- **Note on Dual-Oracle Parity**: Zen 3's fused `vfmadd213pd` rounds `2*zr*zi + ci` once instead of twice, flipping ~1–2 razor-edge boundary pixels out of 256 million relative to strict non-FMA IEEE-754 mul+add (`06a0d252` vs `679553d2`). Both are mathematically valid and deterministically bit-exact across their respective target groups.

---

### 2.9 `http-echo` (Localhost HTTP/1.1 Keep-Alive JSON Echo — Server `cpu 0-11`, Loadgen `cpu 12-15`)
*Strict validation: `200 OK`, JSON `seq` match, `val == 2 * sent_val`, **0 errors** across 10s timed runs at 512 and 2048 concurrent persistent connections.*

| Target | 512 Conns RPS | 512 P99 (µs) | **2048 Conns RPS** | **2048 P99 (µs)** | vs C (2048) | Peak RSS (MB) | Architecture |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `c-clang` | **297,546** | **1,855** | **261,743** | **8,661** | **1.00x** | 253.3 | 12× `SO_REUSEPORT` `epoll` (`EPOLLET`) |
| `c-gcc` | 293,578 | 1,866 | 258,009 | 8,853 | 1.01x | 253.5 | 12× `SO_REUSEPORT` `epoll` (`EPOLLET`) |
| `cpp-gcc` | 290,026 | 1,903 | 247,992 | 9,095 | 1.06x | 253.6 | 12× `SO_REUSEPORT` `epoll` (`std::to_chars`) |
| `zig` | 287,908 | 1,896 | 247,749 | 8,979 | 1.06x | 196.9 | 12× `SO_REUSEPORT` `epoll` (`std.os.linux`) |
| `cpp-clang` | 289,534 | 1,928 | 247,363 | 9,209 | 1.06x | 253.4 | 12× `SO_REUSEPORT` `epoll` (`std::to_chars`) |
| `rust` | 288,683 | 2,046 | 247,051 | 9,041 | 1.06x | **56.9** | 12× thread-per-core `SO_REUSEPORT` `tokio` + `jemalloc` |
| `go` | 253,684 | 2,107 | 222,924 | 9,847 | 1.17x | **32.2** | `net.Listen` + goroutines + `sync.Pool` + `GreenTeaGC` |
| `luajit` | 251,509 | 3,995 | 214,027 | 10,421 | 1.22x | **27.7** | 12× `fork()` `SO_REUSEPORT` `epoll` via `ffi.C` |
| `java-jit` | 243,508 | 4,011 | 210,950 | 10,443 | 1.24x | 4219.3 | Java 25 Virtual Threads + ZGC + THP |
| `deno` | 241,491 | 4,212 | 208,313 | 10,602 | 1.26x | 544.8 | 12× `Deno.serve({ reusePort: true })` isolates |
| `java-aot` | 242,156 | 3,413 | 207,334 | 10,505 | 1.26x | 1264.7 | Substrate VM Virtual Threads + G1 + 2-pass PGO |
| `node` | 119,203 | 9,277 | 111,467 | 36,107 | 2.35x | 1530.7 | 12-worker `node:cluster` + `node:http` |

**Analysis**:
- **The Top-6 Wall (`~288–298k` RPS @ 512 conns, `~247–262k` RPS @ 2048 conns)**: C, C++, Zig, and thread-per-core Tokio Rust all converge at the kernel TCP loopback / syscall saturation frontier (~290k RPS, ~1.8–2.0 ms P99 at 512 conns)!
- **Efficiency Champions**:
  - **Rust (`tokio` thread-per-core)** delivered **288.7k RPS** at just **56.9 MB RSS** (4.5× leaner than C/C++'s pre-allocated `MAX_FD=8192` pools).
  - **Go (`net` + goroutines)** delivered **253.7k RPS** at **32.2 MB RSS** with **2.1 ms P99** — beating LuaJIT/Java/Deno on tail latency while writing clean synchronous-style code!
  - **LuaJIT FFI** hit **251.5k RPS** at **27.7 MB RSS** (lowest memory of all 12 servers!).
  - **Java 25 Virtual Threads** (`java-jit` 243.5k RPS, `java-aot` 242.2k RPS) proved Project Loom scales effortlessly to 2048 concurrent sockets at ~82% of raw `SO_REUSEPORT` C `epoll` throughput!
  - **Deno 2.9 (`241.5k RPS`)** doubled **Node v26 (`119.2k RPS`)** because `reusePort: true` distributes connections in-kernel across 12 independent V8 isolates, whereas `node:cluster` serializes accepts through a primary IPC router.

---

## 3. Host & Toolchain Observations

1. **Clang 23 Instrumentation PGO on Gentoo**: `sys-libs/compiler-rt` on `kleapklop` ships compiler builtins only (`libclang_rt.profile.a` absent), so `c-clang`/`cpp-clang` ran Full LTO + `ld.lld` without instrumentation PGO, whereas `c-gcc`, `cpp-gcc`, `rust` (ships its own `libprofiler_builtins` + `/usr/lib/llvm/23/bin/llvm-profdata`), and `java-aot` (`--pgo-instrument` → `--pgo`) all completed full 2-pass PGO.
2. **Go 1.27 `SIGPROF` on Linux `7.3.5-cachyos-r1`**: `runtime/pprof.StartCPUProfile` triggers `SIGKILL` on the first 100 Hz `SIGPROF` tick on this kernel; short training runs (`json_parse`, <10 ms) completed Pass 2 `-pgo`, while longer runs cleanly used their `GOAMD64=v3 GOEXPERIMENT=greenteagc,simd` builds.
3. **JDK 25 AppCDS Requirement**: Dynamic AppCDS (`-XX:ArchiveClassesAtExit`) ignores directory entries on `-cp`; packaging `ColdStart.class` into `cold_start.jar` enabled valid `128 KiB` AppCDS archive generation (`cold_start.jsa`).
4. **File Descriptor Hard Limit**: `ulimit -Hn = 4096` caps single-process socket concurrency below 4096; `512` and `2048` keep-alive tiers ran cleanly with zero `EMFILE` errors after raising soft `RLIMIT_NOFILE` to `4096`.
