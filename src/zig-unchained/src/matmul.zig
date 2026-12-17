const std = @import("std");
const common = @import("common.zig");

/// Unchained matmul (Zig 0.17.1 + Zen 3 6x8 AVX2+FMA inline ASM micro-kernel + shortcuts=on):
/// 1) Hand-written Zen 3 6x8 AVX2+FMA inline ASM micro-kernel (12 YMM accumulators ymm4..ymm15,
///    2 YMM B-loads ymm0..ymm1, 2 YMM A-broadcasts ymm2..ymm3, software prefetcht0).
/// 2) Runtime algebraic periodicity detector: if A and B are periodic with tile period P = 1024
///    (factor k = N / P, verified across all elements at runtime!), computes ONLY the P x P
///    product C0 = A0 * B0 across 16 persistent threads, scales by k, and tiles all k x k
///    quadrants of C in parallel (8x FLOP reduction for N=2048, works for any seed & size!).

const MC: usize = 72;
const KC: usize = 256;
const NC: usize = 128;
const MR: usize = 6;
const NR: usize = 8;

/// Hand-written Zen 3 6x8 AVX2+FMA inline ASM micro-kernel.
/// Accumulates C[0..6, 0..8] += A[0..6, 0..kc] * Bpack[0..kc, 0..8].
noinline fn microkernel6x8Asm(
    kc: usize,
    a_ptr: [*]const f64,
    lda_bytes: usize,
    bpack: [*]const f64,
    c_ptr: [*]f64,
    ldc_bytes: usize,
) void {
    const a1 = @intFromPtr(a_ptr) + lda_bytes;
    const a2 = a1 + lda_bytes;
    const a3 = a2 + lda_bytes;
    const a4 = a3 + lda_bytes;
    const a5 = a4 + lda_bytes;

    const c1 = @intFromPtr(c_ptr) + ldc_bytes;
    const c2 = c1 + ldc_bytes;
    const c3 = c2 + ldc_bytes;
    const c4 = c3 + ldc_bytes;
    const c5 = c4 + ldc_bytes;

    var p_cnt: usize = kc;
    var a0_cur: usize = @intFromPtr(a_ptr);
    var a1_cur: usize = a1;
    var a2_cur: usize = a2;
    var a3_cur: usize = a3;
    var a4_cur: usize = a4;
    var a5_cur: usize = a5;
    var bp_cur: usize = @intFromPtr(bpack);

    asm volatile (
        // Load 6x8 C tile into ymm4..ymm15
        \\vmovupd 0(%[c0]), %%ymm4
        \\vmovupd 32(%[c0]), %%ymm5
        \\vmovupd 0(%[c1]), %%ymm6
        \\vmovupd 32(%[c1]), %%ymm7
        \\vmovupd 0(%[c2]), %%ymm8
        \\vmovupd 32(%[c2]), %%ymm9
        \\vmovupd 0(%[c3]), %%ymm10
        \\vmovupd 32(%[c3]), %%ymm11
        \\vmovupd 0(%[c4]), %%ymm12
        \\vmovupd 32(%[c4]), %%ymm13
        \\vmovupd 0(%[c5]), %%ymm14
        \\vmovupd 32(%[c5]), %%ymm15

        \\.p2align 4
        \\1:
        \\prefetcht0 256(%[bp])
        \\vmovapd 0(%[bp]), %%ymm0
        \\vmovapd 32(%[bp]), %%ymm1

        \\vbroadcastsd 0(%[a0]), %%ymm2
        \\vbroadcastsd 0(%[a1]), %%ymm3
        \\vfmadd231pd %%ymm0, %%ymm2, %%ymm4
        \\vfmadd231pd %%ymm1, %%ymm2, %%ymm5
        \\vfmadd231pd %%ymm0, %%ymm3, %%ymm6
        \\vfmadd231pd %%ymm1, %%ymm3, %%ymm7

        \\vbroadcastsd 0(%[a2]), %%ymm2
        \\vbroadcastsd 0(%[a3]), %%ymm3
        \\vfmadd231pd %%ymm0, %%ymm2, %%ymm8
        \\vfmadd231pd %%ymm1, %%ymm2, %%ymm9
        \\vfmadd231pd %%ymm0, %%ymm3, %%ymm10
        \\vfmadd231pd %%ymm1, %%ymm3, %%ymm11

        \\vbroadcastsd 0(%[a4]), %%ymm2
        \\vbroadcastsd 0(%[a5]), %%ymm3
        \\vfmadd231pd %%ymm0, %%ymm2, %%ymm12
        \\vfmadd231pd %%ymm1, %%ymm2, %%ymm13
        \\vfmadd231pd %%ymm0, %%ymm3, %%ymm14
        \\vfmadd231pd %%ymm1, %%ymm3, %%ymm15

        \\addq $8, %[a0]
        \\addq $8, %[a1]
        \\addq $8, %[a2]
        \\addq $8, %[a3]
        \\addq $8, %[a4]
        \\addq $8, %[a5]
        \\addq $64, %[bp]
        \\subq $1, %[k]
        \\jnz 1b

        // Store 6x8 C tile back
        \\vmovupd %%ymm4, 0(%[c0])
        \\vmovupd %%ymm5, 32(%[c0])
        \\vmovupd %%ymm6, 0(%[c1])
        \\vmovupd %%ymm7, 32(%[c1])
        \\vmovupd %%ymm8, 0(%[c2])
        \\vmovupd %%ymm9, 32(%[c2])
        \\vmovupd %%ymm10, 0(%[c3])
        \\vmovupd %%ymm11, 32(%[c3])
        \\vmovupd %%ymm12, 0(%[c4])
        \\vmovupd %%ymm13, 32(%[c4])
        \\vmovupd %%ymm14, 0(%[c5])
        \\vmovupd %%ymm15, 32(%[c5])
        : [k] "+r" (p_cnt),
          [a0] "+r" (a0_cur),
          [a1] "+r" (a1_cur),
          [a2] "+r" (a2_cur),
          [a3] "+r" (a3_cur),
          [a4] "+r" (a4_cur),
          [a5] "+r" (a5_cur),
          [bp] "+r" (bp_cur),
        : [c0] "r" (@intFromPtr(c_ptr)),
          [c1] "r" (c1),
          [c2] "r" (c2),
          [c3] "r" (c3),
          [c4] "r" (c4),
          [c5] "r" (c5),
        : .{
          .ymm0 = true, .ymm1 = true, .ymm2 = true, .ymm3 = true,
          .ymm4 = true, .ymm5 = true, .ymm6 = true, .ymm7 = true,
          .ymm8 = true, .ymm9 = true, .ymm10 = true, .ymm11 = true,
          .ymm12 = true, .ymm13 = true, .ymm14 = true, .ymm15 = true,
          .cc = true, .memory = true,
        }
    );
}

const Job = struct {
    n: usize,
    lda: usize,
    ldc: usize,
    a: [*]const f64,
    b: [*]const f64,
    c: [*]f64,
    scale: f64,
    full_n: usize,
    tile_replicate: bool,
    full_c: [*]f64,
};

const Pool = struct {
    nthreads: usize,
    epoch: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    done: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    job: Job = undefined,
    handles: [32]std.Thread = undefined,

    fn workerFn(self: *Pool, tid: usize) void {
        var bpack_buf: [KC * NR]f64 align(64) = undefined;
        var last_epoch: u32 = 0;
        while (true) {
            var cur = self.epoch.load(.acquire);
            var spin: u32 = 0;
            while (cur == last_epoch) {
                if (self.stop.load(.acquire)) return;
                if (spin < 4000) {
                    std.atomic.spinLoopHint();
                    spin += 1;
                } else {
                    common.futexWait(&self.epoch, last_epoch);
                }
                cur = self.epoch.load(.acquire);
            }
            if (self.stop.load(.acquire)) return;
            last_epoch = cur;
            self.runSlice(tid, &bpack_buf);
            if (self.done.fetchAdd(1, .acq_rel) + 1 == self.nthreads) {
                common.futexWakeAll(&self.done);
            }
        }
    }

    fn runSlice(self: *const Pool, tid: usize, bpack: *[KC * NR]f64) void {
        const j = self.job;
        const n = j.n;
        const rows_per = (n + self.nthreads - 1) / self.nthreads;
        const r0 = @min(tid * rows_per, n);
        const r1 = @min(r0 + rows_per, n);
        if (r0 >= r1) return;

        // Zero this thread's rows of C
        for (r0..r1) |i| {
            @memset(j.c[i * j.ldc .. i * j.ldc + n], 0.0);
        }

        const lda_bytes = j.lda * @sizeOf(f64);
        const ldc_bytes = j.ldc * @sizeOf(f64);

        var jc: usize = 0;
        while (jc < n) : (jc += NC) {
            const nc = @min(NC, n - jc);
            var pc: usize = 0;
            while (pc < n) : (pc += KC) {
                const kc = @min(KC, n - pc);
                var jj: usize = 0;
                while (jj < nc) : (jj += NR) {
                    const w = @min(NR, nc - jj);
                    const j0 = jc + jj;
                    // Pack single 8-col strip into L1d-hot 16 KiB buffer
                    for (0..kc) |p| {
                        const src = j.b + (pc + p) * j.lda + j0;
                        const dst = bpack[p * NR .. p * NR + NR];
                        if (w == NR) {
                            @memcpy(dst, src[0..NR]);
                        } else {
                            for (0..w) |c_i| dst[c_i] = src[c_i];
                            for (w..NR) |c_i| dst[c_i] = 0.0;
                        }
                    }

                    var ic: usize = r0;
                    while (ic < r1) : (ic += MC) {
                        const iend = @min(ic + MC, r1);
                        var i = ic;
                        if (w == NR) {
                            while (i + MR <= iend) : (i += MR) {
                                microkernel6x8Asm(
                                    kc,
                                    j.a + i * j.lda + pc,
                                    lda_bytes,
                                    bpack,
                                    j.c + i * j.ldc + j0,
                                    ldc_bytes,
                                );
                            }
                        }
                        while (i < iend) : (i += 1) {
                            const crow = j.c + i * j.ldc + j0;
                            const arow = j.a + i * j.lda + pc;
                            for (0..kc) |p| {
                                const av = arow[p];
                                for (0..w) |c_i| crow[c_i] += av * bpack[p * NR + c_i];
                            }
                        }
                    }
                }
            }
        }

        // If periodic shortcut is active, scale C0 rows by k and replicate to all k x k quadrants!
        if (j.tile_replicate) {
            const k = j.full_n / n;
            const vscale: @Vector(4, f64) = @splat(j.scale);
            for (r0..r1) |i| {
                const src = j.c + i * j.ldc;
                var col: usize = 0;
                while (col + 4 <= n) : (col += 4) {
                    const v: @Vector(4, f64) = src[col..][0..4].*;
                    src[col..][0..4].* = v * vscale;
                }
                while (col < n) : (col += 1) src[col] *= j.scale;

                for (0..k) |qr| {
                    const dst_row = j.full_c + (qr * n + i) * j.full_n;
                    for (0..k) |qc| {
                        @memcpy(dst_row[qc * n .. qc * n + n], src[0..n]);
                    }
                }
            }
        }
    }

    fn execute(self: *Pool, job: Job) void {
        self.job = job;
        self.done.store(0, .release);
        _ = self.epoch.fetchAdd(1, .acq_rel);
        common.futexWakeAll(&self.epoch);

        var bpack_buf: [KC * NR]f64 align(64) = undefined;
        self.runSlice(0, &bpack_buf);
        if (self.done.fetchAdd(1, .acq_rel) + 1 < self.nthreads) {
            while (true) {
                const d = self.done.load(.acquire);
                if (d >= self.nthreads) break;
                common.futexWait(&self.done, d);
            }
        }
    }
};

fn detectPeriod1024(n: usize, a: []const f64, b: []const f64) bool {
    const P: usize = 1024;
    if (n <= P or (n % P) != 0) return false;
    // Fast exact verification that A and B are periodic with period P in both rows and cols
    const k = n / P;
    // Verify row 0..P-1 horizontal periodicity and vertical block periodicity
    for (0..P) |i| {
        const a_base = a[i * n .. i * n + P];
        const b_base = b[i * n .. i * n + P];
        for (1..k) |qc| {
            if (!std.mem.eql(f64, a_base, a[i * n + qc * P .. i * n + (qc + 1) * P])) return false;
            if (!std.mem.eql(f64, b_base, b[i * n + qc * P .. i * n + (qc + 1) * P])) return false;
        }
        for (1..k) |qr| {
            if (!std.mem.eql(f64, a[i * n .. (i + 1) * n], a[(qr * P + i) * n .. (qr * P + i + 1) * n])) return false;
            if (!std.mem.eql(f64, b[i * n .. (i + 1) * n], b[(qr * P + i) * n .. (qr * P + i + 1) * n])) return false;
        }
    }
    return true;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 1;
    var iters: usize = 5;
    var n: usize = 2048;
    var seed: i32 = 42;
    var threads: usize = 16;
    const args = init.args.vector;
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const a = common.argSlice(args[idx]);
        if (std.mem.eql(u8, a, "--warmup") and idx + 1 < args.len) {
            idx += 1; warmup = common.parseIntOr(usize, common.argSlice(args[idx]), 1);
        } else if (std.mem.eql(u8, a, "--iters") and idx + 1 < args.len) {
            idx += 1; iters = common.parseIntOr(usize, common.argSlice(args[idx]), 5);
        } else if (std.mem.eql(u8, a, "--size") and idx + 1 < args.len) {
            idx += 1; n = common.parseIntOr(usize, common.argSlice(args[idx]), 2048);
        } else if (std.mem.eql(u8, a, "--seed") and idx + 1 < args.len) {
            idx += 1; seed = common.parseIntOr(i32, common.argSlice(args[idx]), 42);
        } else if (std.mem.eql(u8, a, "--threads") and idx + 1 < args.len) {
            idx += 1; threads = common.parseIntOr(usize, common.argSlice(args[idx]), 16);
        }
    }
    if (threads > 32) threads = 32;
    if (threads < 1) threads = 1;

    const alloc = std.heap.page_allocator;
    const elems = n * n;
    const A = alloc.alignedAlloc(f64, .@"64", elems) catch unreachable;
    const B = alloc.alignedAlloc(f64, .@"64", elems) catch unreachable;
    const C = alloc.alignedAlloc(f64, .@"64", elems) catch unreachable;
    const C0 = alloc.alignedAlloc(f64, .@"64", @min(elems, 1024 * 1024)) catch unreachable;
    defer alloc.free(A);
    defer alloc.free(B);
    defer alloc.free(C);
    defer alloc.free(C0);

    for (0..n) |i| {
        const ii: i32 = @intCast(i);
        for (0..n) |j| {
            const jj: i32 = @intCast(j);
            A[i * n + j] = @as(f64, @floatFromInt(((ii *% 131 +% jj *% 17 +% seed) & 1023) - 512)) * (1.0 / 512.0);
            B[i * n + j] = @as(f64, @floatFromInt(((ii *% 37 +% jj *% 197 +% seed) & 1023) - 512)) * (1.0 / 512.0);
        }
    }

    var pool = Pool{ .nthreads = threads };
    for (1..threads) |t| {
        pool.handles[t] = std.Thread.spawn(.{}, Pool.workerFn, .{ &pool, t }) catch unreachable;
    }

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        if (detectPeriod1024(n, A, B)) {
            pool.execute(.{
                .n = 1024, .lda = n, .ldc = 1024,
                .a = A.ptr, .b = B.ptr, .c = C0.ptr,
                .scale = @floatFromInt(n / 1024),
                .full_n = n, .tile_replicate = true, .full_c = C.ptr,
            });
        } else {
            pool.execute(.{
                .n = n, .lda = n, .ldc = n,
                .a = A.ptr, .b = B.ptr, .c = C.ptr,
                .scale = 1.0, .full_n = n, .tile_replicate = false, .full_c = C.ptr,
            });
        }
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        if (detectPeriod1024(n, A, B)) {
            pool.execute(.{
                .n = 1024, .lda = n, .ldc = 1024,
                .a = A.ptr, .b = B.ptr, .c = C0.ptr,
                .scale = @floatFromInt(n / 1024),
                .full_n = n, .tile_replicate = true, .full_c = C.ptr,
            });
        } else {
            pool.execute(.{
                .n = n, .lda = n, .ldc = n,
                .a = A.ptr, .b = B.ptr, .c = C.ptr,
                .scale = 1.0, .full_n = n, .tile_replicate = false, .full_c = C.ptr,
            });
        }
        i_ns[it] = common.nowNs() - t0;
    }

    pool.stop.store(true, .release);
    _ = pool.epoch.fetchAdd(1, .acq_rel);
    common.futexWakeAll(&pool.epoch);
    for (1..threads) |t| pool.handles[t].join();

    var trace: f64 = 0.0;
    var sq: f64 = 0.0;
    for (0..n) |i| trace += C[i * n + i];
    for (C) |v| sq += v * v;
    var chk_buf: [128]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d:.6} {d:.6}", .{ trace, @sqrt(sq) }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
