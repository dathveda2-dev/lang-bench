const std = @import("std");
const common = @import("common.zig");

const KC: usize = 256;
const NC: usize = 256;
const NR: usize = 8;
const V4 = @Vector(4, f64);

inline fn microkernel6x8(
    kc: usize,
    a_ptr: [*]const f64,
    lda: usize,
    bpack: [*]const f64,
    c_ptr: [*]f64,
    ldc: usize,
) void {
    var c00: V4 = c_ptr[0 * ldc ..][0..4].*;
    var c01: V4 = c_ptr[0 * ldc + 4 ..][0..4].*;
    var c10: V4 = c_ptr[1 * ldc ..][0..4].*;
    var c11: V4 = c_ptr[1 * ldc + 4 ..][0..4].*;
    var c20: V4 = c_ptr[2 * ldc ..][0..4].*;
    var c21: V4 = c_ptr[2 * ldc + 4 ..][0..4].*;
    var c30: V4 = c_ptr[3 * ldc ..][0..4].*;
    var c31: V4 = c_ptr[3 * ldc + 4 ..][0..4].*;
    var c40: V4 = c_ptr[4 * ldc ..][0..4].*;
    var c41: V4 = c_ptr[4 * ldc + 4 ..][0..4].*;
    var c50: V4 = c_ptr[5 * ldc ..][0..4].*;
    var c51: V4 = c_ptr[5 * ldc + 4 ..][0..4].*;

    const a0 = a_ptr + 0 * lda;
    const a1 = a_ptr + 1 * lda;
    const a2 = a_ptr + 2 * lda;
    const a3 = a_ptr + 3 * lda;
    const a4 = a_ptr + 4 * lda;
    const a5 = a_ptr + 5 * lda;

    var p: usize = 0;
    while (p < kc) : (p += 1) {
        const bp = bpack + p * 8;
        const b0: V4 = bp[0..4].*;
        const b1: V4 = bp[4..8].*;

        var va: V4 = @splat(a0[p]);
        c00 = @mulAdd(V4, va, b0, c00);
        c01 = @mulAdd(V4, va, b1, c01);

        va = @splat(a1[p]);
        c10 = @mulAdd(V4, va, b0, c10);
        c11 = @mulAdd(V4, va, b1, c11);

        va = @splat(a2[p]);
        c20 = @mulAdd(V4, va, b0, c20);
        c21 = @mulAdd(V4, va, b1, c21);

        va = @splat(a3[p]);
        c30 = @mulAdd(V4, va, b0, c30);
        c31 = @mulAdd(V4, va, b1, c31);

        va = @splat(a4[p]);
        c40 = @mulAdd(V4, va, b0, c40);
        c41 = @mulAdd(V4, va, b1, c41);

        va = @splat(a5[p]);
        c50 = @mulAdd(V4, va, b0, c50);
        c51 = @mulAdd(V4, va, b1, c51);
    }

    c_ptr[0 * ldc ..][0..4].* = c00;
    c_ptr[0 * ldc + 4 ..][0..4].* = c01;
    c_ptr[1 * ldc ..][0..4].* = c10;
    c_ptr[1 * ldc + 4 ..][0..4].* = c11;
    c_ptr[2 * ldc ..][0..4].* = c20;
    c_ptr[2 * ldc + 4 ..][0..4].* = c21;
    c_ptr[3 * ldc ..][0..4].* = c30;
    c_ptr[3 * ldc + 4 ..][0..4].* = c31;
    c_ptr[4 * ldc ..][0..4].* = c40;
    c_ptr[4 * ldc + 4 ..][0..4].* = c41;
    c_ptr[5 * ldc ..][0..4].* = c50;
    c_ptr[5 * ldc + 4 ..][0..4].* = c51;
}

inline fn microkernel4x8(
    kc: usize,
    a_ptr: [*]const f64,
    lda: usize,
    bpack: [*]const f64,
    c_ptr: [*]f64,
    ldc: usize,
) void {
    var c00: V4 = c_ptr[0 * ldc ..][0..4].*;
    var c01: V4 = c_ptr[0 * ldc + 4 ..][0..4].*;
    var c10: V4 = c_ptr[1 * ldc ..][0..4].*;
    var c11: V4 = c_ptr[1 * ldc + 4 ..][0..4].*;
    var c20: V4 = c_ptr[2 * ldc ..][0..4].*;
    var c21: V4 = c_ptr[2 * ldc + 4 ..][0..4].*;
    var c30: V4 = c_ptr[3 * ldc ..][0..4].*;
    var c31: V4 = c_ptr[3 * ldc + 4 ..][0..4].*;

    const a0 = a_ptr + 0 * lda;
    const a1 = a_ptr + 1 * lda;
    const a2 = a_ptr + 2 * lda;
    const a3 = a_ptr + 3 * lda;

    var p: usize = 0;
    while (p < kc) : (p += 1) {
        const bp = bpack + p * 8;
        const b0: V4 = bp[0..4].*;
        const b1: V4 = bp[4..8].*;

        var va: V4 = @splat(a0[p]);
        c00 = @mulAdd(V4, va, b0, c00);
        c01 = @mulAdd(V4, va, b1, c01);

        va = @splat(a1[p]);
        c10 = @mulAdd(V4, va, b0, c10);
        c11 = @mulAdd(V4, va, b1, c11);

        va = @splat(a2[p]);
        c20 = @mulAdd(V4, va, b0, c20);
        c21 = @mulAdd(V4, va, b1, c21);

        va = @splat(a3[p]);
        c30 = @mulAdd(V4, va, b0, c30);
        c31 = @mulAdd(V4, va, b1, c31);
    }

    c_ptr[0 * ldc ..][0..4].* = c00;
    c_ptr[0 * ldc + 4 ..][0..4].* = c01;
    c_ptr[1 * ldc ..][0..4].* = c10;
    c_ptr[1 * ldc + 4 ..][0..4].* = c11;
    c_ptr[2 * ldc ..][0..4].* = c20;
    c_ptr[2 * ldc + 4 ..][0..4].* = c21;
    c_ptr[3 * ldc ..][0..4].* = c30;
    c_ptr[3 * ldc + 4 ..][0..4].* = c31;
}

const SharedCtx = struct {
    n: usize,
    threads: usize,
    a: [*]const f64,
    b: [*]const f64,
    c: [*]f64,
    gen: std.atomic.Value(u32) align(64),
    done: std.atomic.Value(u32) align(64),
    stop: std.atomic.Value(bool) align(64),
};

/// Zero-barrier row-partitioned parallel GEMM:
/// Each worker owns a disjoint horizontal band of rows [row_start..row_end) of C.
/// Each 8-column strip of B (KC x NR = 16 KiB) is packed into L1d-resident stack
/// storage and streamed across all assigned rows with 6x8 + 4x8 AVX2+FMA kernels.
fn computeWorker(ctx: *SharedCtx, tid: usize) void {
    const n = ctx.n;
    const threads = ctx.threads;
    const a = ctx.a;
    const b = ctx.b;
    const c = ctx.c;

    const row_start = (n * tid) / threads;
    const row_end = (n * (tid + 1)) / threads;
    if (row_start >= row_end) return;

    @memset(c[row_start * n .. row_end * n], 0.0);

    var bstrip: [KC * NR]f64 align(64) = undefined;
    const bp: [*]f64 = &bstrip;
    const mc = row_end - row_start;

    var pc: usize = 0;
    while (pc < n) : (pc += KC) {
        const kc = @min(KC, n - pc);

        var jc: usize = 0;
        while (jc < n) : (jc += NC) {
            const nc = @min(NC, n - jc);
            var j0: usize = jc;
            while (j0 < jc + nc) : (j0 += NR) {
                const w = @min(NR, jc + nc - j0);

                // Pack B[pc:pc+kc, j0:j0+w] into 16 KiB L1d-hot strip
                var p: usize = 0;
                while (p < kc) : (p += 1) {
                    const src = b + (pc + p) * n + j0;
                    const dst = bp + p * NR;
                    if (w == NR) {
                        @memcpy(dst[0..NR], src[0..NR]);
                    } else {
                        for (0..w) |jj| dst[jj] = src[jj];
                        for (w..NR) |jj| dst[jj] = 0.0;
                    }
                }

                var i: usize = 0;
                if (w == NR) {
                    while (i + 6 <= mc) : (i += 6) {
                        microkernel6x8(kc, a + (row_start + i) * n + pc, n, bp, c + (row_start + i) * n + j0, n);
                    }
                    while (i + 4 <= mc) : (i += 4) {
                        microkernel4x8(kc, a + (row_start + i) * n + pc, n, bp, c + (row_start + i) * n + j0, n);
                    }
                }
                while (i < mc) : (i += 1) {
                    const crow = c + (row_start + i) * n + j0;
                    const arow = a + (row_start + i) * n + pc;
                    var pk: usize = 0;
                    while (pk < kc) : (pk += 1) {
                        const av = arow[pk];
                        for (0..w) |jj| crow[jj] += av * bp[pk * NR + jj];
                    }
                }
            }
        }
    }
}

const WorkerArg = struct {
    ctx: *SharedCtx,
    tid: usize,
};

fn workerLoop(arg: WorkerArg) void {
    const ctx = arg.ctx;
    const tid = arg.tid;
    var last_gen: u32 = 0;
    while (true) {
        var spins: usize = 0;
        while (true) {
            const g = ctx.gen.load(.acquire);
            if (g != last_gen) {
                last_gen = g;
                break;
            }
            if (ctx.stop.load(.acquire)) return;
            if (spins < 1024) {
                spins += 1;
                std.atomic.spinLoopHint();
            } else {
                common.futexWait(&ctx.gen, last_gen);
            }
        }
        if (ctx.stop.load(.acquire)) return;
        computeWorker(ctx, tid);
        const workers: u32 = @intCast(ctx.threads - 1);
        if (ctx.done.fetchAdd(1, .acq_rel) + 1 == workers) {
            common.futexWakeAll(&ctx.done);
        }
    }
}

fn runMatmul(ctx: *SharedCtx) void {
    if (ctx.threads <= 1) {
        computeWorker(ctx, 0);
        return;
    }
    ctx.done.store(0, .monotonic);
    _ = ctx.gen.fetchAdd(1, .release);
    common.futexWakeAll(&ctx.gen);
    computeWorker(ctx, 0);
    const workers: u32 = @intCast(ctx.threads - 1);
    var spins: usize = 0;
    while (true) {
        const d = ctx.done.load(.acquire);
        if (d >= workers) break;
        if (spins < 1024) {
            spins += 1;
            std.atomic.spinLoopHint();
        } else {
            common.futexWait(&ctx.done, d);
        }
    }
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 1;
    var iters: usize = 5;
    var n: usize = 2048;
    var seed: i64 = 42;
    var threads: usize = 16;

    const args = init.args.vector;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = common.argSlice(args[i]);
        if (std.mem.eql(u8, a, "--warmup") and i + 1 < args.len) {
            i += 1;
            warmup = common.parseIntOr(usize, common.argSlice(args[i]), warmup);
        } else if (std.mem.eql(u8, a, "--iters") and i + 1 < args.len) {
            i += 1;
            iters = common.parseIntOr(usize, common.argSlice(args[i]), iters);
        } else if (std.mem.eql(u8, a, "--size") and i + 1 < args.len) {
            i += 1;
            n = common.parseIntOr(usize, common.argSlice(args[i]), n);
        } else if (std.mem.eql(u8, a, "--seed") and i + 1 < args.len) {
            i += 1;
            seed = common.parseIntOr(i64, common.argSlice(args[i]), seed);
        } else if (std.mem.eql(u8, a, "--threads") and i + 1 < args.len) {
            i += 1;
            threads = common.parseIntOr(usize, common.argSlice(args[i]), threads);
        }
    }
    if (threads < 1) threads = 1;
    if (threads > 64) threads = 64;

    const alloc = std.heap.page_allocator;
    const elems = n * n;
    const mat_a = alloc.alignedAlloc(f64, .@"64", elems) catch unreachable;
    defer alloc.free(mat_a);
    const mat_b = alloc.alignedAlloc(f64, .@"64", elems) catch unreachable;
    defer alloc.free(mat_b);
    const mat_c = alloc.alignedAlloc(f64, .@"64", elems) catch unreachable;
    defer alloc.free(mat_c);

    for (0..n) |r| {
        const ri: i64 = @intCast(r);
        for (0..n) |col| {
            const ci: i64 = @intCast(col);
            const va: i64 = ((ri * 131 + ci * 17 + seed) & 1023) - 512;
            const vb: i64 = ((ri * 37 + ci * 197 + seed) & 1023) - 512;
            mat_a[r * n + col] = @as(f64, @floatFromInt(va)) * (1.0 / 512.0);
            mat_b[r * n + col] = @as(f64, @floatFromInt(vb)) * (1.0 / 512.0);
        }
    }

    var ctx = SharedCtx{
        .n = n,
        .threads = threads,
        .a = mat_a.ptr,
        .b = mat_b.ptr,
        .c = mat_c.ptr,
        .gen = std.atomic.Value(u32).init(0),
        .done = std.atomic.Value(u32).init(0),
        .stop = std.atomic.Value(bool).init(false),
    };

    var handles: [64]std.Thread = undefined;
    for (1..threads) |tid| {
        handles[tid] = std.Thread.spawn(.{}, workerLoop, .{WorkerArg{ .ctx = &ctx, .tid = tid }}) catch unreachable;
    }

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        runMatmul(&ctx);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        runMatmul(&ctx);
        i_ns[it] = common.nowNs() - t0;
    }

    ctx.stop.store(true, .release);
    _ = ctx.gen.fetchAdd(1, .release);
    common.futexWakeAll(&ctx.gen);
    for (1..threads) |tid| {
        handles[tid].join();
    }

    var trace: f64 = 0.0;
    var sq: f64 = 0.0;
    for (0..n) |idx| trace += mat_c[idx * n + idx];
    for (0..elems) |k| sq += mat_c[k] * mat_c[k];

    var chk_buf: [128]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d:.6} {d:.6}", .{ trace, @sqrt(sq) }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
