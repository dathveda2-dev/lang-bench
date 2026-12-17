# Peak Optimization Playbook & Language Selection Guide

Practical engineering reference derived directly from verified hardware-PMU benchmarks across **12 compiler/runtime targets** on `AMD Ryzen 7 PRO 5850U` (Zen 3, 8C/16T, Linux).

---

## 1. What Language & Runtime to Use for What

| Workload / Use Case | Primary Pick | Strong Alternative | Why (Evidence from `lang-bench`) |
| :--- | :--- | :--- | :--- |
| **CLI tools, init/boot utilities, tiny static binaries, serverless cold-start** | **Zig `0.17+`** (`1.66 ms`, 2.5 KiB ELF) | **C / Rust** (`1.9–2.1 ms`) or **GraalVM AOT** (`3.38 ms`) | Zero dynamic-linker overhead; static binaries start 12–40× faster than Node/Deno/JVM. |
| **Maximum multi-core numerical / SIMD / HPC compute** | **Zig `0.17+`** or **Rust (LTO+PGO)** | **C/C++ (Clang for FP SIMD, GCC+PGO for integer/L1)** | Zig (`125.6 ms` / 137 GFLOPS) & Rust (`131.6 ms`) beat OpenMP C/C++ by avoiding thread barriers; LLVM leads FP vector scheduling (`nbody`), GCC+PGO leads L1 integer loops (`sieve`, 4.59 IPC). |
| **High-throughput parsers, codecs, data pipelines (1–2 GB/s/core)** | **C++23 (GCC+PGO)** or **C / Zig / Rust** | **Oracle GraalVM 25 JIT** (`1.40 GB/s`!) | Zero-copy AVX2/SWAR streaming hits **1.4–1.6 GB/s** on 100 MB NDJSON (10× faster than allocating DOM parsers like V8 `JSON.parse`). |
| **Memory-safe high-concurrency network services (low RAM + peak RPS)** | **Rust (thread-per-core Tokio + `SO_REUSEPORT` + `jemalloc`)** | **Go `1.27+` (`GreenTeaGC` + `sync.Pool`)** | Rust hit **288.7k RPS @ 56.9 MB RSS**; Go hit **253.7k RPS @ 32.2 MB RSS** with 2.1 ms P99 and simple synchronous goroutine code. |
| **Raw kernel-limit networking / proxies / custom protocol engines** | **C (Clang Full LTO)** or **Zig (`std.os.linux`)** | **LuaJIT 2.1 (`SO_REUSEPORT` `epoll` / OpenResty)** | C/Zig hit **297.5k RPS @ 1.85 ms P99**; LuaJIT FFI hit **251.5k RPS @ 27.7 MB RSS** (lowest memory of all 12 servers). |
| **Fast-iterating backend services with SIMD + simple concurrency** | **Go `1.27+` (`GOAMD64=v3`, `greenteagc,simd`)** | **Java 25 (GraalVM JIT/AOT + Virtual Threads)** | Go 1.27 ranked #5 overall (`1.21x` of C!), matching Rust in overall speed with tiny RSS and fast compiles. |
| **Long-running enterprise JVMs, complex object graphs, low-pause services** | **Oracle GraalVM 25 JIT (THP + ZGC/ParallelGC)** | **GraalVM `native-image` (2-pass PGO)** when startup/RAM matter | Tied `c-gcc` on `hashmap-churn` (`1.00x`), hit 1.40 GB/s JSON, 243.5k RPS on Virtual Threads; switch to `native-image --pgo` for 19× faster startup and 10–100× lower RAM. |
| **TypeScript/JS edge servers, APIs, full-stack web tooling** | **Deno `2.9+` (`reusePort` + tuned V8)** | **Node `v26+`** (only when native npm/CJS ecosystem mandates it) | Deno beat Node on **8/9 workloads**, with **2.0× HTTP throughput** (`241.5k` vs `119.2k` RPS), 3× lower RAM, and 3.4× lower P99 latency. |
| **Embedded scripting, game modding, plugin runtimes** | **LuaJIT `2.1` + FFI** | **Zig/Rust WASM** (if sandboxing is required) | `3.29 ms` startup, near-Go FP/JSON/HTTP throughput when using flat FFI structs (avoid deep recursion to stay on-trace!). |

---

## 2. Universal Rules That Beat Language Choice Every Time

Before tuning compiler flags, apply these four architectural rules — each delivered **2× to 15× gains** in `lang-bench`:

1. **Eliminate Per-Item Heap Allocations (Arenas, `sync.Pool`, Zero-Copy Slices)**
   - Streaming zero-copy JSON parsing hit **1,588 MB/s** vs **158 MB/s** for allocating parsers (**10×**).
   - Bump arenas (`aligned_alloc` slab, `bumpalo`, `ArenaAllocator`, pointer-free `[]Node` slices) cut `binary-trees` time by **2–10×** and RSS by **10–30×**.
2. **Design for Cache Lines & Register Blocking, Not Just Big-O**
   - Size working sets to L1d (`32 KiB` on Zen 3 for `sieve` → 4.59 IPC, <2% cache misses).
   - Pack matrix panels (`NR=8` contiguous `f64` strips) and accumulate in `4×8` or `6×8` YMM register tiles (`matmul` → **137 GFLOPS**).
   - Use flat open-addressing / SIMD SwissTables with 1-byte control tags (`16-way` SSE2/AVX2 or `8-way` SWAR) instead of pointer-chasing chained maps.
3. **Avoid Thread Barriers & Cross-Core Lock Contention**
   - Persistent thread pools + disjoint row/column partitioning or atomic chunk work-stealing beat OpenMP's per-tile `#pragma omp barrier` by **30–50%** on `matmul` (`125.6 ms` vs `188.3 ms`).
   - For network servers, use **thread-per-core `SO_REUSEPORT`** (independent `epoll` loops or `tokio::runtime::Builder::new_current_thread()` per core) so the kernel load-balances sockets with zero user-space accept locks.
4. **Always Profile With Hardware PMU Counters Before Optimizing**
   - `perf stat -e cycles:u,instructions:u,cache-references:u,cache-misses:u,branch-misses:u`:
     - **High IPC (>3.5), Low Cache Miss (<5%)** (`sieve`, `json-parse`): front-end/instruction-count bound → unroll, use `POPCNT`/`TZCNT`/SIMD.
     - **Low IPC (<1.0), High Cache Miss (>40%)** (`hashmap-churn`): DRAM/TLB bound → shrink slot size, pack keys inline, enable Transparent Huge Pages, prefetch.
     - **Low IPC (<1.0), Low Cache Miss (<10%)** (OpenMP `matmul`): synchronization/barrier or FP-dependency-chain bound → remove barriers, unroll accumulators to expose FMA latency hiding.

---

## 3. Per-Language Peak Build & Coding Recipes

### C & C++23 (Meson + Ninja + Full LTO + 2-Pass PGO + `libjemalloc`)
```bash
# Pass 1: Instrument + Full LTO
CC=gcc CXX=g++ meson setup build-pgo src/ \
  -Dbuildtype=release -Doptimization=3 -Db_lto=true -Db_ndebug=true -Db_pgo=generate
ninja -C build-pgo
# Run representative training workload (different seed than benchmark!)
./build-pgo/my_app --seed 1337
# Pass 2: Consume PGO profile + Full LTO
meson configure build-pgo -Db_pgo=use
ninja -C build-pgo
```
- **Precision-safe Zen 3 flags**: `-march=native -mtune=native -fno-math-errno -fno-trapping-math -ffp-contract=fast -funroll-loops -fno-plt -fomit-frame-pointer -falign-functions=32` (+ `-fipa-pta -falign-loops=32` for GCC; `-fuse-ld=lld -fvectorize -fslp-vectorize` for Clang).
- **C++23 extras**: `-std=c++23 -fno-exceptions -fno-rtti`, `std::to_chars`/`std::from_chars`, `std::pmr::monotonic_buffer_resource`, `std::popcount`.
- **Allocator**: Link `-ljemalloc` for general heap-heavy apps; use custom 64-byte-aligned bump arenas for phase-scoped allocations.
- **Compiler choice**: Use **Clang** for AVX2/FMA floating-point kernels (`nbody` 58% faster than GCC); use **GCC + 2-pass PGO** for branchy integer/L1-resident/recursive loops (`sieve` 54% faster, `binary-trees` 2.2× faster than Clang).

### Rust (Cargo + Fat LTO + LLVM 23 2-Pass PGO + `ld.lld` + `jemalloc`)
Put LTO/panic/CGU in `Cargo.toml` (never in `RUSTFLAGS`, which breaks build scripts using `-C embed-bitcode=no`!):
```toml
[profile.release]
opt-level = 3
lto = "fat"
codegen-units = 1
panic = "abort"
strip = "symbols"
```
```bash
BASE="-C target-cpu=native -C target-feature=+avx2,+fma,+bmi2,+popcnt -C link-arg=-fuse-ld=lld"
# Pass 1
RUSTFLAGS="$BASE -C profile-generate=/tmp/pgo" cargo build --release
./target/release/my_app --seed 1337
llvm-profdata merge -o /tmp/pgo/merged.profdata /tmp/pgo/*.profraw
# Pass 2
RUSTFLAGS="$BASE -C profile-use=/tmp/pgo/merged.profdata -C llvm-args=-pgo-warn-missing-function=false" cargo build --release
```
- **Peak crates**: `rayon` (work-stealing), `bumpalo` (arenas), `rustc-hash` (`FxHashMap`), `tikv-jemallocator` (`#[global_allocator]`), `socket2` + `tokio` (`new_current_thread()` + `LocalSet` per core with `SO_REUSEPORT`), and `#[target_feature(enable = "avx2,fma")]` with `std::arch::x86_64::*`.

### Zig `0.17+` (`build.zig` + `ReleaseFast` + Full LTO + `.single_threaded`)
```zig
const mod = b.createModule(.{
    .root_source_file = b.path("src/main.zig"),
    .target = b.resolveTargetQuery(.{ .cpu_model = .native }),
    .optimize = .fast, // -Doptimize=ReleaseFast
    .single_threaded = true, // set false only for MT binaries!
    .strip = true,
    .omit_frame_pointer = true,
});
exe.lto = .full;
```
- **Peak idioms**: `@Vector(4, f64)` / `@Vector(32, u8)` / `@Vector(16, i8)` SIMD, `@mulAdd` for FMA, `@popCount`, 64-byte-aligned `HeapCache` / bump arenas, persistent spin-then-futex thread pools (`std.os.linux.FUTEX`), and direct `std.os.linux` `SO_REUSEPORT` `epoll`.

### Go `1.27+` (`GOAMD64=v3` + `GOEXPERIMENT=greenteagc,simd` + `-pgo`)
```bash
GOAMD64=v3 GOEXPERIMENT=greenteagc,simd go build -pgo=default.pgo -ldflags="-s -w" ./cmd/app
```
- **Peak idioms**:
  - Use `simd/archsimd` (`Float64x4`, `Uint8x32`, `Uint8x16`) for AVX2+FMA math, JSON scanning, and SwissTable probing.
  - **CRITICAL**: Always call `archsimd.ClearAVXUpperBits()` (`VZEROUPPER`) when exiting a 256-bit AVX2 hot loop back into scalar SSE Go code — prevents catastrophic ~100× AVX-SSE transition penalties!
  - Use pointer-free `int32`-indexed flat slices (`noscan`) for tree/graph arenas so the GC never scans them.
  - Tune `GOGC=200..400` and `GOMAXPROCS`, reuse I/O buffers with `sync.Pool`, and enable `TCP_NODELAY`.

### Java — Oracle GraalVM `25+` (JIT + `native-image` 2-Pass PGO)
- **Peak Steady-State Compute / Memory (JIT)**:
  ```bash
  java -server -XX:+UseParallelGC -XX:+AlwaysPreTouch -XX:+UseTransparentHugePages \
       -Xms4g -Xmx4g -XX:NewRatio=1 --add-modules jdk.incubator.vector -cp classes Main
  ```
- **Peak Low-Tail-Latency Concurrency (`http-echo` / Services)**:
  ```bash
  java -server -XX:+UseZGC -XX:+AlwaysPreTouch -XX:+UseTransparentHugePages \
       -Xms4g -Xmx4g -cp classes HttpEcho
  ```
  Use Java 25 Virtual Threads (`Executors.newVirtualThreadPerTaskExecutor()`) with reusable per-connection `byte[]` buffers.
- **Peak Startup (JIT with JAR-backed AppCDS)**:
  ```bash
  jar cf app.jar -C classes Main.class
  java -XX:ArchiveClassesAtExit=app.jsa -XX:TieredStopAtLevel=1 -XX:+UseSerialGC -Xms16m -Xmx64m -cp app.jar Main 1337
  java -Xshare:on -XX:SharedArchiveFile=app.jsa -XX:TieredStopAtLevel=1 -XX:+UseSerialGC -Xms16m -Xmx64m -cp app.jar Main 42
  ```
- **Peak AOT Native Binary (2-Pass PGO)**:
  ```bash
  native-image -O3 -march=native --gc=G1 --pgo-instrument --no-fallback -J--add-modules=jdk.incubator.vector -cp classes Main main_inst
  ./main_inst -XX:ProfilesDumpFile=main.iprof --seed 1337
  native-image -O3 -march=native --gc=G1 --pgo=main.iprof --no-fallback -J--add-modules=jdk.incubator.vector -cp classes Main main
  ```
- **Code idioms**: `jdk.incubator.vector.DoubleVector` (`SPECIES_256`), `MethodHandles.byteArrayViewVarHandle(long[].class, ByteOrder.LITTLE_ENDIAN)` for SWAR byte scanning and SwissTable probing, primitive arrays instead of boxed `Long`/`Integer` collections.

### JS/TS — Deno `2.9+` & Node `v26+` (Tuned V8)
- **Steady-state flags**: `--max-old-space-size=4096 --max-semi-space-size=256 --no-lazy` (enlarged 256 MB nursery cuts minor GC frequency; omit on CLI cold-start!).
- **Code idioms**: `Float64Array`/`Uint32Array`, `Math.imul` for 32-bit integer math (avoid `BigInt` in tight loops), monomorphic class shapes, `SharedArrayBuffer` + `Atomics.add` persistent Worker pools, and **`Deno.serve({ reusePort: true })`** across N worker isolates (2× faster than Node `cluster`!).

### LuaJIT `2.1` (Trace-Tuned + FFI)
- **Steady-state flags**: `luajit -O3 -Omaxtrace=8000 -Omaxrecord=16000 -Omaxmcode=8192 -Oloopunroll=60 -Ohotloop=20` (use `luajit -joff` for sub-millisecond CLI scripts).
- **Code idioms**: Replace boxed Lua tables with `ffi.new` flat C-structs/arrays, keep hot loops flat and **non-recursive** (recursion aborts traces!), use `bit.*` ops, and scale multi-core via POSIX `ffi.C.fork()` + `mmap(MAP_SHARED | MAP_ANONYMOUS)` or `SO_REUSEPORT` `epoll`.
