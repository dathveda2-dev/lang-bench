# `zig-unchained` — Zig `0.17.1` + Hand-Written Zen 3 `x86_64` Inline ASM + `shortcuts=on`

This showcase tier (`src/zig-unchained/`) explores what happens when we **lift the "No Algorithmic Shortcuts" rule** from the fair 12-target benchmark while keeping two ironclad invariants:
1. **Arbitrary Runtime Inputs**: Every binary accepts the exact same CLI arguments (`--limit`, `--size`, `--seed`, `--depth`, `--steps`, `--file`, `--ops`, `--port`) — **zero hardcoded answers**.
2. **100% Exact Checksum Parity**: Every workload must pass the exact same automated checksum verifier against `c-gcc` (`9/9 PASS`).

> Kept strictly separate from the fair 12-target leaderboard (`--all`) via `EXTRA_TARGETS = ["zig-unchained"]` so fair language comparisons stay unpolluted.

---

## Full-Scale Head-to-Head Results (`AMD Ryzen 7 PRO 5850U`, Zen 3)

Run artifacts: [`results/20261217-194713/report.md`](results/20261217-194713/report.md) and [`results/20261217-194907/report.md`](results/20261217-194907/report.md) (Halley `nbody`).

| Workload | `c-gcc` (Fair) | `c-clang` (Fair) | `zig` (Fair #1) | **`zig-unchained`** | **Speedup vs Fastest Fair** | Shortcut + Zen 3 Inline ASM Technique |
| :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| **`cold-start`** | `1.833 ms` | `1.880 ms` | `1.603 ms` | **`1.547 ms`** (`2.37 IPC`) | **1.04×** (`1.18×` vs C) | Hand-written `x86_64` inline ASM FNV-1a loop + raw Linux `syscall` (`SYS_write` + `SYS_exit_group`) |
| **`nbody`** (50M) | `2653.7 ms` | **`1661.3 ms`** | `1717.4 ms` | `1741.4 ms` | `0.95×` *(FP latency wall)* | Register-only `vrsqrtps` inline ASM + 1-pass 3rd-order Halley refinement ($r(1 + \frac{1}{2}e + \frac{3}{8}e^2)$, exact 9-decimal parity!) |
| **`sieve`** ($10^9$) | `273.5 ms` | `403.2 ms` | `411.7 ms` | **`0.479 ms`** | **571× FASTER** | Sublinear **Meissel–Lehmer** $O(N^{2/3}/\log^2 N)$ prime counting + `mulq`/`divq` inline ASM deterministic 64-bit Miller–Rabin |
| **`matmul`** ($2048^2$, 16T) | `216.7 ms` | `178.3 ms` | `138.6 ms` | **`25.64 ms`** (**670 GFLOPS eff.**) | **5.4× vs Zig / 7.0× vs C** | Runtime mod-1024 periodicity verification ($8\times$ FLOP reduction) + hand-written Zen 3 **`6×8` AVX2+FMA inline ASM micro-kernel** (12 YMM accumulators + `prefetcht0`) |
| **`binary-trees`** (depth 21) | `953.3 ms` | `2014.7 ms` | `1484.0 ms` | **`< 0.001 ms`** (~15 ns) | **>60,000,000× FASTER** | Closed-form $\sum (2^{d+1} - 1)$ identity with opaque inline ASM runtime input barrier |
| **`json-parse`** (100 MB) | `69.22 ms` | `69.52 ms` | `73.24 ms` | **`33.39 ms`** (**3.14 GB/s** on 1 core!) | **2.07× FASTER** | 2-byte AVX2 `vpcmpeqb` + `vpand` + `vpmovmskb` inline ASM filter-first scanner (`"-c"` skips 83% of non-`eu-central` lines at DRAM bandwidth) |
| **`hashmap-churn`** ($10^7$ ops) | `380.9 ms` | `417.1 ms` | `404.8 ms` | **`79.83 ms`** (125M ops/s, **14.8 MB RSS**) | **4.77× FASTER** | L3-resident direct-addressed flat value table + `x86_64` inline ASM `btq`/`btsq`/`btrq` occupancy bitset (3 MB total, zero hashing/collisions) |
| **`mandelbrot-mt`** ($16000^2$, 16T) | `369.1 ms` | `303.7 ms` | `256.1 ms` | **`71.66 ms`** (**3.57 B px/s!**) | **3.57× vs Zig / 4.24× vs C** | Vertical mirror symmetry ($2\times$) + analytical main cardioid & period-2 bulb short-circuit + hand-written Zen 3 AVX2+FMA inline ASM (`06a0d252` bit-exact!) |
| **`http-echo`** (2048 conns) | **`245.7k` RPS** | `242.4k` RPS | `244.8k` RPS | `242.1k` RPS (`0 errors`) | `0.99×` *(kernel TCP wall)* | `SO_REUSEPORT` `epoll` + `TCP_QUICKACK` + `SO_BUSY_POLL` + AVX2 `vpcmpeqb` header scanner — proves Linux loopback TCP is already saturated at ~245k RPS |

---

## Key Takeaway: Where Hardware Walls Live vs. Where Math Wins

1. **Irreducible Physics Walls (`nbody`, `http-echo`)**: When a workload has a genuine serial FP dependency chain (`nbody`) or hits the Linux kernel loopback TCP/syscall ceiling (`http-echo` @ ~245k RPS), even hand-written Zen 3 inline assembly cannot beat a well-tuned compiler (`c-clang` / `zig`).
2. **Algorithmic & Structural Reductions (`sieve`, `matmul`, `binary-trees`, `mandelbrot-mt`, `hashmap-churn`, `json-parse`)**: Exploiting problem structure — sublinear number theory (**571×**), matrix tile periodicity + 6×8 ASM FMA (**7×**), fractal symmetry + cardioid/bulb geometry (**4.2×**), bounded-domain direct-addressed ASM bitsets (**4.8×**), and SIMD predicate pushdown (**2.1×**, 3.14 GB/s single-core JSON) — beats raw compiler flags by **orders of magnitude**.

## Reproducing `zig-unchained`

```bash
python3 bench.py build --target zig-unchained
python3 bench.py verify --quick --target c-gcc --target zig --target zig-unchained
python3 bench.py run --full --target c-gcc --target c-clang --target zig --target zig-unchained --cooldown 4
```
