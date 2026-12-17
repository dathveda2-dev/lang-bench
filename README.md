# `lang-bench` — Peak-Optimized Multi-Language Performance Benchmarks (Zen 3)

A scientifically rigorous, reproducible benchmarking suite evaluating **12 compiler & runtime targets** (across **8 languages**) over **9 workloads** spanning 4 distinct performance dimensions — where **every language is tuned to its maximum practical production optimization ceiling** (native build systems, Full/Fat LTO, 2-pass PGO, Zen 3 AVX2+FMA SIMD, custom arenas/SwissTables, `libjemalloc`, Go 1.27 `archsimd`+`greenteagc`, Oracle GraalVM 25 Enterprise JIT/AOT, tuned V8 flags, and LuaJIT FFI).

> **Deep Dives Included:**
> - [**`FINDINGS.md`**](FINDINGS.md) — Exhaustive hardware-PMU analysis (`IPC`, cache misses, Peak RSS, P95/P99 latency, thermal logs) explaining *why* every language won or lost on every workload.
> - [**`OPTIMIZATION_GUIDE.md`**](OPTIMIZATION_GUIDE.md) — Practical engineering handbook on *how* to write & build programs at peak optimization and *what language/runtime to use for what*.
> - [**`UNCHAINED.md`**](UNCHAINED.md) — Bonus **"No-Limits" (`zig-unchained`: Zig `0.17.1` + hand-written Zen 3 `x86_64` inline ASM + `shortcuts=on`)** showcase hitting **571×** on `sieve`, **7×** on `matmul`, **4.8×** on `hashmap-churn`, **4.2×** on `mandelbrot-mt`, and **3.14 GB/s** single-core JSON.
> - [**`results/20261217-192122/`**](results/20261217-192122/) — Complete raw data (`report.md`, `summary.csv`, `results.json`) from the verified 108/108 full run.

---

## Headline Leaderboard (`AMD Ryzen 7 PRO 5850U`, 8C/16T Zen 3, Gentoo Linux)

Geometric mean latency ratio vs. the fastest `C` (`c-gcc` or `c-clang`) target per workload (`1.00x` = parity with fastest C, **lower is faster**):

| Rank | Target | Compiler / Runtime | Compute (3) | Memory (3) | Concurrency (2) | Cold-Start (1) | **Overall GeoMean** | Category Highlights |
| ---: | :--- | :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| **1** | **`zig`** | Zig `0.17.1` (`ReleaseFast`, LTO, `@Vector`) | **1.05x** | 1.24x | **0.95x** | **0.87x** | **1.06x** | #1 `cold-start` (`1.66 ms`), #1 `matmul` (`125.6 ms` / 137 GFLOPS), #1 `mandelbrot-mt` (`245.3 ms`) |
| **2** | **`c-gcc`** | GCC `16.2.1` (Meson, Full LTO, 2-pass PGO) | 1.22x | **1.00x** | 1.01x | 1.01x | **1.07x** | #1 `binary-trees` (`948 ms`), #1 `hashmap-churn` (`368.1 ms`), tied #1 `sieve` (`278.9 ms`, 4.59 IPC) |
| **3** | **`c-clang`** | Clang `23.1.6` (Meson, Full LTO, `ld.lld`) | 1.15x | 1.35x | 1.00x | 1.00x | **1.16x** | #1 `nbody` (`1672 ms`), #1 `http-echo` (`297.5k` / `261.7k` req/s, 0 errors) |
| **4** | **`cpp-gcc`** | G++ `16.2.1` (`C++23`, Meson, LTO, 2-pass PGO) | 1.21x | 1.40x | 1.00x | 1.00x | **1.19x** | #1 `sieve` (`278.2 ms`), #1 `json-parse` (`66.0 ms` = **1.59 GB/s** RFC-8259) |
| **5** | **`go`** | Go `1.27.3` (`GOAMD64=v3`, `greenteagc,simd`) | 1.23x | 1.28x | 1.04x | 1.31x | **1.21x** | #2 `binary-trees` (`1126 ms`), #3 `sieve`/`matmul`/`mandelbrot-mt`, `253.7k` RPS @ **32 MB RSS** |
| **6** | **`rust`** | Rust `1.99.1` (Fat LTO, LLVM 23 2-pass PGO) | 1.06x | 1.67x | 0.97x | 1.10x | **1.22x** | #2 `matmul` (`131.6 ms`, IQR `0.29 ms`), #2 `mandelbrot-mt` (`257.6 ms`), `288.7k` RPS @ **57 MB RSS** |
| **7** | **`cpp-clang`** | Clang++ `23.1.6` (`C++23`, Meson, LTO, `ld.lld`) | 1.20x | 1.66x | 1.00x | 1.01x | **1.26x** | #2 `nbody` (`1716 ms`), #4 `mandelbrot-mt` (`269.6 ms`) |
| **8** | **`java-aot`** | Oracle GraalVM `25.0.5` `native-image` (2-pass PGO) | 1.26x | 1.48x | 1.31x | 1.76x | **1.39x** | **19.4× faster startup** than JVM (`3.38 ms`); beat `c-gcc` on `nbody` & `matmul` |
| **9** | **`java-jit`** | Oracle GraalVM `25.0.5` JIT (THP, ParallelGC/ZGC) | 1.42x | 1.41x | 1.35x | 34.15x | **2.00x** | Tied `c-gcc` on `hashmap-churn` (`368.8 ms`, **1.00x**); `74.7 ms` (1.40 GB/s) on 100 MB JSON |
| **10** | **`luajit`** | LuaJIT `2.1` (`-O3` tuned traces + FFI) | 3.16x | 8.87x | 3.27x | 1.72x | **4.20x** | `3.29 ms` startup (beats `java-aot`); `251.5k` RPS @ **27.7 MB RSS** (lowest HTTP memory!) |
| **11** | **`deno`** | Deno `2.9.8` (V8 tuned + `reusePort`) | 4.37x | 8.79x | 2.82x | 10.67x | **5.52x** | Beat Node on **8/9 workloads**; **2.0× Node RPS** (`241.5k` vs `119.2k`) & 3.4× lower P99 |
| **12** | **`node`** | Node `v26.13.1` (V8 tuned + 12-worker `cluster`) | 4.69x | 9.53x | 3.94x | 16.42x | **6.57x** | `119.2k` / `111.5k` req/s on 12-worker HTTP keep-alive cluster |

---

## Methodology & Verification Gates

```mermaid
flowchart TD
    A["Host Prep (Governor=performance, THP=always, k10temp)"] --> B["Peak Build (Meson/Cargo/Zig/Go/GraalVM + LTO + 2-Pass PGO)"]
    B --> C["Correctness Gate (108/108 Exact Checksum Parity)"]
    C --> D["A/A Noise Baseline (nbody drift = 0.04% < 1.5%)"]
    D --> E["Anti-DCE Assembly Audit (16/16 SIMD + 10x Instruction Scaling)"]
    E --> F["Cold-Start (100 Spawns, cpu 2) / Steady-State (In-Process Warmup + Monotonic ns)"]
    E --> G["HTTP-Echo (Server cpu 0-11, C epoll Loadgen cpu 12-15, 512 & 2048 conns)"]
    F --> H["Dedicated perf stat PMU Pass (5 Simultaneous Zen 3 Counters)"]
    H --> I["Statistical Aggregator (Median, IQR, P95, P99, MaxRSS, k10temp)"]
    G --> I
```

### The "No Cheating" Contract
Every optimization realistic in production engineering is encouraged (AVX2+FMA intrinsics, `unsafe`, custom arenas/SwissTables, LTO, 2-pass PGO, `libjemalloc`, JVM/V8/LuaJIT runtime flags) under four strict invariants:
1. **Exact Verifiable Output**: Every target prints a deterministic checksum verified automatically against the `c-gcc` oracle (0 mismatches allowed across 108/108 runs).
2. **No Dead-Code Elimination**: All timed kernels depend on runtime CLI inputs and feed directly into the verified checksum. Confirmed via `tools/verify_anti_dce.py` (`objdump` + `perf stat` instruction count scaling).
3. **No Algorithmic Shortcuts**: Identical asymptotic algorithms across languages (e.g., full RFC-8259 JSON parsing on 100 MB NDJSON with varied key orders & escapes; true 50-iteration Mandelbrot; exact `splitmix32` key/action stream for hash map churn; JSON body parsing & `val * 2` doubling on HTTP echo).
4. **No External C Compute Wrappers**: Calling `libblas` or `simdjson` from LuaJIT/JS/Python is disallowed; pure language compute + OS kernel syscalls only.

### Host & Toolchain Provenance
- **Host**: `kleapklop` — AMD Ryzen 7 PRO 5850U (8 cores / 16 threads, Zen 3, AVX2/FMA/BMI2/POPCNT, 32 KiB L1d/core, 512 KiB L2/core, 16 MiB shared L3), 30 GiB RAM.
- **OS / Kernel**: Gentoo Linux `2.18` (`x86_64`), kernel `7.3.5-cachyos-r1 #1 SMP PREEMPT_DYNAMIC`, CPU governor `performance`, THP `[always]`.
- **Verification Results**:
  - `python3 bench.py verify --quick --all` → **108/108 PASS**
  - `python3 bench.py aa-check --workload nbody` → **0.04% drift** (`2704.050 ms` vs `2705.062 ms`)
  - `python3 tools/verify_anti_dce.py` → **16/16 PASS**
  - `python3 bench.py run --full --all --cooldown 4` → **108/108 PASS** (27m36s, 0 HTTP errors)

---

## Repository Layout

```text
.
├── README.md                     # Executive summary & quick-start
├── FINDINGS.md                   # Exhaustive per-workload analysis & hardware PMU deep dive
├── OPTIMIZATION_GUIDE.md         # Practical playbook: how to optimize & what to use for what
├── bench.py                      # Main orchestrator CLI (build, verify, aa-check, run)
├── harness/                      # Config, PGO/LTO builders, runner, perf probe, validator, report
├── tools/
│   ├── gen_ndjson.py             # Deterministic 1 MB & 100 MB NDJSON dataset generator
│   ├── verify_anti_dce.py        # objdump Zen 3 SIMD + perf stat instruction scaling audit
│   └── http_loadgen/             # Meson-compiled multi-threaded C epoll HTTP/1.1 load generator
├── results/20261217-192122/      # Full verified benchmark outputs (report.md, summary.csv, results.json)
└── src/                          # 8 peak-optimized language source trees (9 workloads each)
    ├── c/                        # Meson + GCC 16 (LTO+PGO) & Clang 23 (LTO+lld)
    ├── cpp/                      # Meson + C++23 (-fno-exceptions -fno-rtti)
    ├── rust/                     # Cargo + Fat LTO + LLVM 23 PGO + rayon/bumpalo/rustc-hash/tokio/jemalloc
    ├── zig/                      # Zig 0.17.1 ReleaseFast + Full LTO + @Vector SIMD
    ├── go/                       # Go 1.27.3 GOAMD64=v3 + GOEXPERIMENT=greenteagc,simd
    ├── java/                     # Oracle GraalVM 25 JIT (AppCDS/THP/Vector API/VThreads) & native-image PGO
    ├── js/                       # Node v26 & Deno 2.9 tuned V8 + SharedArrayBuffer + reusePort/cluster
    └── luajit/                   # LuaJIT 2.1 tuned trace limits + FFI arenas + fork/mmap/epoll
```

---

## Reproducing the Benchmarks

```bash
# 1. Build all 12 targets (+ deterministic NDJSON datasets + epoll loadgen + 2-pass PGO)
python3 bench.py build --all

# 2. Run fast 108-target checksum verification gate
python3 bench.py verify --quick --all

# 3. Validate host noise floor (< 1.5% drift) and anti-DCE SIMD assembly
python3 bench.py aa-check --workload nbody
python3 tools/verify_anti_dce.py

# 4. Run the full benchmark suite with perf stat & thermal cooldowns
python3 bench.py run --full --all --cooldown 4
```

You can also target subsets cleanly:
```bash
python3 bench.py build --target zig --target rust --workload matmul --workload nbody
python3 bench.py run --full --target zig --target c-gcc --target rust --workload matmul
```
