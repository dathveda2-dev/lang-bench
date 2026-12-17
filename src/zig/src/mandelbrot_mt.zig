const std = @import("std");
const common = @import("common.zig");

const V4 = @Vector(4, f64);
const rev4 = [16]u8{ 0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15 };

const SharedCtx = struct {
    size: usize,
    row_bytes: usize,
    inv_n: f64,
    cr_tbl: [*]align(64) f64,
    out: [*]align(64) u8,
    threads: usize,
    next_row: std.atomic.Value(usize) align(64),
    gen: std.atomic.Value(u32) align(64),
    done: std.atomic.Value(u32) align(64),
    stop: std.atomic.Value(bool) align(64),
};

fn computeRows(ctx: *SharedCtx) void {
    const size = ctx.size;
    const row_bytes = ctx.row_bytes;
    const inv_n = ctx.inv_n;
    const cr_tbl = ctx.cr_tbl;
    const out = ctx.out;

    const vfour: V4 = @splat(4.0);
    const vtwo: V4 = @splat(2.0);
    const chunk: usize = 16;

    while (true) {
        const y_start = ctx.next_row.fetchAdd(chunk, .monotonic);
        if (y_start >= size) break;
        const y_end = @min(y_start + chunk, size);

        var y = y_start;
        while (y < y_end) : (y += 1) {
            const ci: V4 = @splat(@mulAdd(f64, @as(f64, @floatFromInt(y)), inv_n, -1.0));
            const row = out + y * row_bytes;

            var xb: usize = 0;
            while (xb < row_bytes) : (xb += 1) {
                const x = xb << 3;
                const cr0: V4 = cr_tbl[x..][0..4].*;
                const cr1: V4 = cr_tbl[x + 4 ..][0..4].*;

                var zr0 = cr0;
                var zi0 = ci;
                var zr1 = cr1;
                var zi1 = ci;
                var tr0 = zr0 * zr0;
                var ti0 = zi0 * zi0;
                var tr1 = zr1 * zr1;
                var ti1 = zi1 * zi1;

                var iter: usize = 0;
                while (iter < 49) : (iter += 1) {
                    if ((iter & 3) == 3) {
                        const m0: u4 = @bitCast((tr0 + ti0) <= vfour);
                        const m1: u4 = @bitCast((tr1 + ti1) <= vfour);
                        if ((m0 | m1) == 0) break;
                    }
                    zi0 = @mulAdd(V4, vtwo * zr0, zi0, ci);
                    zr0 = (tr0 - ti0) + cr0;
                    tr0 = zr0 * zr0;
                    ti0 = zi0 * zi0;

                    zi1 = @mulAdd(V4, vtwo * zr1, zi1, ci);
                    zr1 = (tr1 - ti1) + cr1;
                    tr1 = zr1 * zr1;
                    ti1 = zi1 * zi1;
                }

                const m0: u4 = @bitCast((tr0 + ti0) <= vfour);
                const m1: u4 = @bitCast((tr1 + ti1) <= vfour);
                row[xb] = (rev4[m0] << 4) | rev4[m1];
            }
        }
    }
}

fn workerLoop(ctx: *SharedCtx) void {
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
        computeRows(ctx);
        const workers: u32 = @intCast(ctx.threads - 1);
        if (ctx.done.fetchAdd(1, .acq_rel) + 1 == workers) {
            common.futexWakeAll(&ctx.done);
        }
    }
}

fn runMandelbrot(ctx: *SharedCtx) u32 {
    const size = ctx.size;
    const inv_n = ctx.inv_n;
    for (0..size) |x| {
        ctx.cr_tbl[x] = @mulAdd(f64, @as(f64, @floatFromInt(x)), inv_n, -1.5);
    }

    ctx.next_row.store(0, .monotonic);
    if (ctx.threads <= 1) {
        computeRows(ctx);
    } else {
        ctx.done.store(0, .monotonic);
        _ = ctx.gen.fetchAdd(1, .release);
        common.futexWakeAll(&ctx.gen);
        computeRows(ctx);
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

    const total = size * ctx.row_bytes;
    const out = ctx.out;
    var h: u32 = 0x811c9dc5;
    for (0..total) |i| {
        h ^= out[i];
        h *%= 0x01000193;
    }
    return h;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 1;
    var iters: usize = 5;
    var size: usize = 16000;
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
            size = common.parseIntOr(usize, common.argSlice(args[i]), size);
        } else if (std.mem.eql(u8, a, "--threads") and i + 1 < args.len) {
            i += 1;
            threads = common.parseIntOr(usize, common.argSlice(args[i]), threads);
        }
    }
    if (threads < 1) threads = 1;
    if (threads > 64) threads = 64;

    const alloc = std.heap.page_allocator;
    const row_bytes = size >> 3;
    const out = alloc.alignedAlloc(u8, .@"64", size * row_bytes) catch unreachable;
    defer alloc.free(out);
    const cr_tbl = alloc.alignedAlloc(f64, .@"64", size) catch unreachable;
    defer alloc.free(cr_tbl);

    var ctx = SharedCtx{
        .size = size,
        .row_bytes = row_bytes,
        .inv_n = 2.0 / @as(f64, @floatFromInt(size)),
        .cr_tbl = cr_tbl.ptr,
        .out = out.ptr,
        .threads = threads,
        .next_row = std.atomic.Value(usize).init(0),
        .gen = std.atomic.Value(u32).init(0),
        .done = std.atomic.Value(u32).init(0),
        .stop = std.atomic.Value(bool).init(false),
    };

    var handles: [64]std.Thread = undefined;
    for (1..threads) |tid| {
        handles[tid] = std.Thread.spawn(.{}, workerLoop, .{&ctx}) catch unreachable;
    }

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var h: u32 = 0;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        h = runMandelbrot(&ctx);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        h = runMandelbrot(&ctx);
        i_ns[it] = common.nowNs() - t0;
    }

    ctx.stop.store(true, .release);
    _ = ctx.gen.fetchAdd(1, .release);
    common.futexWakeAll(&ctx.gen);
    for (1..threads) |tid| {
        handles[tid].join();
    }

    var chk_buf: [32]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{x:0>8}", .{h}) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
