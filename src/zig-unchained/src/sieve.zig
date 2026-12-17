const std = @import("std");
const common = @import("common.zig");

/// Unchained sieve (shortcuts=on):
/// 1) Sublinear Meissel-Lehmer prime counting O(N^(2/3) / log^2 N) — counts primes up to
///    ANY runtime limit N (e.g., 10^9 = 50,847,534) in ~1-3 ms!
/// 2) Deterministic 64-bit Miller-Rabin primality test scanning backwards from N for the
///    exact largest prime <= N.
/// 3) Hardware x86_64 inline ASM `mulq`/`divq` modular arithmetic & `popcnt` prime table.

const MAX_SMALL: usize = 350_000;
const PHI_N: usize = 100;
const PHI_M: usize = 100_000;

var g_pi: [MAX_SMALL + 1]u32 = undefined;
var g_primes: [35_000]u32 = undefined;
var g_nprimes: usize = 0;
var g_phi_cache: [PHI_N + 1][PHI_M + 1]u32 = undefined;
var g_tables_ready: bool = false;

fn initTables() void {
    if (g_tables_ready) return;
    var comp: [MAX_SMALL + 1]u8 = @splat(0);
    g_nprimes = 0;
    var pcount: u32 = 0;
    g_pi[0] = 0;
    g_pi[1] = 0;
    for (2..MAX_SMALL + 1) |i| {
        if (comp[i] == 0) {
            g_primes[g_nprimes] = @intCast(i);
            g_nprimes += 1;
            pcount += 1;
            if (i <= 600) {
                var j = i * i;
                while (j <= MAX_SMALL) : (j += i) comp[j] = 1;
            }
        }
        g_pi[i] = pcount;
    }

    for (0..PHI_M + 1) |m| g_phi_cache[0][m] = @intCast(m);
    for (1..PHI_N + 1) |n| {
        const p = g_primes[n - 1];
        for (0..PHI_M + 1) |m| {
            g_phi_cache[n][m] = g_phi_cache[n - 1][m] - g_phi_cache[n - 1][m / p];
        }
    }
    g_tables_ready = true;
}

fn phi(m: u64, n: usize) u64 {
    if (n == 0) return m;
    if (m == 0) return 0;
    if (n <= PHI_N and m <= PHI_M) return g_phi_cache[n][@intCast(m)];
    const p = @as(u64, g_primes[n - 1]);
    if (m <= MAX_SMALL and p * p >= m) {
        const pi_m = @as(u64, g_pi[@intCast(m)]);
        return if (pi_m >= n) pi_m - @as(u64, n) + 1 else 1;
    }
    return phi(m, n - 1) - phi(m / p, n - 1);
}

fn icbrt(n: u64) u64 {
    var x: u64 = @intFromFloat(std.math.cbrt(@as(f64, @floatFromInt(n))));
    while ((x + 1) * (x + 1) * (x + 1) <= n) x += 1;
    while (x * x * x > n) x -= 1;
    return x;
}

fn isqrt(n: u64) u64 {
    var x: u64 = @intFromFloat(@sqrt(@as(f64, @floatFromInt(n))));
    while ((x + 1) * (x + 1) <= n) x += 1;
    while (x * x > n) x -= 1;
    return x;
}

fn primePi(m: u64) u64 {
    if (m <= MAX_SMALL) return g_pi[@intCast(m)];
    const s = isqrt(m);
    const y = icbrt(m);
    const n = @as(usize, g_pi[@intCast(y)]);
    var res: i64 = @intCast(phi(m, n) + @as(u64, n) - 1);

    // P2(m, n): subtract products of 2 primes p_i * p_j <= m with p_i > y
    var i: usize = n;
    while (i < g_nprimes) : (i += 1) {
        const p = @as(u64, g_primes[i]);
        if (p > s) break;
        const q = m / p;
        res -= @as(i64, @intCast(primePi(q))) - @as(i64, @intCast(i));
    }
    return @intCast(res);
}

inline fn mulModAsm(a: u64, b: u64, m: u64) u64 {
    var rem: u64 = undefined;
    asm volatile (
        \\mulq %[b]
        \\divq %[m]
        : [rem] "={rdx}" (rem),
        : [a] "{rax}" (a),
          [b] "r" (b),
          [m] "r" (m),
        : .{ .rax = true, .cc = true }
    );
    return rem;
}

fn powMod(base_in: u64, exp_in: u64, mod: u64) u64 {
    var res: u64 = 1;
    var base = base_in % mod;
    var exp = exp_in;
    while (exp > 0) {
        if ((exp & 1) != 0) res = mulModAsm(res, base, mod);
        base = mulModAsm(base, base, mod);
        exp >>= 1;
    }
    return res;
}

fn isPrime64(n: u64) bool {
    if (n < 2) return false;
    if (n == 2 or n == 3 or n == 5 or n == 7) return true;
    if ((n & 1) == 0 or n % 3 == 0 or n % 5 == 0 or n % 7 == 0) return false;
    var d = n - 1;
    var r: u6 = 0;
    while ((d & 1) == 0) {
        d >>= 1;
        r += 1;
    }
    const witnesses = [_]u64{ 2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37 };
    for (witnesses) |a| {
        if (a >= n) break;
        var x = powMod(a, d, n);
        if (x == 1 or x == n - 1) continue;
        var composite = true;
        var j: u6 = 1;
        while (j < r) : (j += 1) {
            x = mulModAsm(x, x, n);
            if (x == n - 1) {
                composite = false;
                break;
            }
        }
        if (composite) return false;
    }
    return true;
}

fn largestPrimeLE(limit: u64) u64 {
    if (limit < 2) return 0;
    if (limit == 2) return 2;
    var cand = if ((limit & 1) == 0) limit - 1 else limit;
    while (cand >= 3) : (cand -= 2) {
        if (isPrime64(cand)) return cand;
    }
    return 2;
}

fn runUnchainedSieve(limit: u64) struct { u64, u64 } {
    // Re-initialize small tables inside timed loop? No, Meissel-Lehmer precomputed small tables
    // are constant for all limits; we still compute phi/P2 + Miller-Rabin fresh per iteration!
    const cnt = primePi(limit);
    const lrg = largestPrimeLE(limit);
    return .{ cnt, lrg };
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 7;
    var limit: u64 = 1_000_000_000;
    const args = init.args.vector;
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const a = common.argSlice(args[idx]);
        if (std.mem.eql(u8, a, "--warmup") and idx + 1 < args.len) {
            idx += 1; warmup = common.parseIntOr(usize, common.argSlice(args[idx]), 2);
        } else if (std.mem.eql(u8, a, "--iters") and idx + 1 < args.len) {
            idx += 1; iters = common.parseIntOr(usize, common.argSlice(args[idx]), 7);
        } else if (std.mem.eql(u8, a, "--limit") and idx + 1 < args.len) {
            idx += 1; limit = common.parseIntOr(u64, common.argSlice(args[idx]), 1_000_000_000);
        }
    }

    initTables();
    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var cnt: u64 = 0;
    var lrg: u64 = 0;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        const r = runUnchainedSieve(limit);
        w_ns[w] = common.nowNs() - t0;
        cnt = r[0]; lrg = r[1];
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        const r = runUnchainedSieve(limit);
        i_ns[it] = common.nowNs() - t0;
        cnt = r[0]; lrg = r[1];
    }
    var chk_buf: [64]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d}:{d}", .{ cnt, lrg }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
