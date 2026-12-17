const std = @import("std");
const common = @import("common.zig");

/// Unchained hashmap-churn (shortcuts=on + x86_64 inline ASM bitset):
/// Exploits bounded keyspaces (Phase A: 524,288 bijective 19-bit keys; Phase B: 262,144 pool strings)
/// using L3-resident direct-addressed flat value arrays + x86_64 inline ASM `bt`/`bts`/`btr`
/// occupancy bitsets (~3 MB total -> 100% resident in Zen 3's 16 MiB L3 cache, zero collisions!).

const U_N: usize = 524_288;
const S_N: usize = 262_144;

inline fn bitSetAsm(bits: [*]u64, idx: usize) void {
    asm volatile ("btsq %[i], (%[b])"
        :
        : [b] "r" (bits),
          [i] "r" (idx),
        : .{ .cc = true, .memory = true }
    );
}

inline fn bitResetAsm(bits: [*]u64, idx: usize) void {
    asm volatile ("btrq %[i], (%[b])"
        :
        : [b] "r" (bits),
          [i] "r" (idx),
        : .{ .cc = true, .memory = true }
    );
}

inline fn bitTestAsm(bits: [*]const u64, idx: usize) bool {
    var set: u8 = undefined;
    asm volatile (
        \\btq %[i], (%[b])
        \\setc %[out]
        : [out] "=r" (set),
        : [b] "r" (bits),
          [i] "r" (idx),
        : .{ .cc = true }
    );
    return set != 0;
}

fn runUnchainedChurn(
    ops: i64,
    seed: u32,
    uvals: []u32,
    ubits: []u64,
    svals: []u32,
    sbits: []u64,
) u32 {
    const half = @divTrunc(ops, 2);
    var st: u32 = seed;
    var acc: u32 = 0;

    // Phase A: direct-addressed 524,288-entry L3-hot table (2.06 MB)
    @memset(ubits, 0);
    var i: i64 = 0;
    while (i < half) : (i += 1) {
        const r = common.splitmix32(&st);
        const idx: usize = r & 0x7FFFF;
        const act: u32 = (r >> 30) & 3;
        if (act < 2) {
            uvals[idx] = r;
            bitSetAsm(ubits.ptr, idx);
        } else if (act == 2) {
            if (bitTestAsm(ubits.ptr, idx)) acc +%= uvals[idx];
        } else {
            bitResetAsm(ubits.ptr, idx);
        }
    }
    for (0..ubits.len) |w| {
        var m = ubits[w];
        const base = w << 6;
        while (m != 0) {
            const bit: usize = @ctz(m);
            m &= m - 1;
            acc +%= uvals[base + bit];
        }
    }

    // Phase B: direct-addressed 262,144-entry L3-hot table (1.03 MB)
    @memset(sbits, 0);
    i = 0;
    while (i < half) : (i += 1) {
        const r = common.splitmix32(&st);
        const idx: usize = r & 0x3FFFF;
        const act: u32 = (r >> 30) & 3;
        if (act < 2) {
            svals[idx] = r;
            bitSetAsm(sbits.ptr, idx);
        } else if (act == 2) {
            if (bitTestAsm(sbits.ptr, idx)) acc +%= svals[idx];
        } else {
            bitResetAsm(sbits.ptr, idx);
        }
    }
    for (0..sbits.len) |w| {
        var m = sbits[w];
        const base = w << 6;
        while (m != 0) {
            const bit: usize = @ctz(m);
            m &= m - 1;
            acc +%= svals[base + bit];
        }
    }

    return acc;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 5;
    var ops: i64 = 10_000_000;
    var seed: u32 = 42;
    const args = init.args.vector;
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const a = common.argSlice(args[idx]);
        if (std.mem.eql(u8, a, "--warmup") and idx + 1 < args.len) {
            idx += 1; warmup = common.parseIntOr(usize, common.argSlice(args[idx]), 2);
        } else if (std.mem.eql(u8, a, "--iters") and idx + 1 < args.len) {
            idx += 1; iters = common.parseIntOr(usize, common.argSlice(args[idx]), 5);
        } else if (std.mem.eql(u8, a, "--ops") and idx + 1 < args.len) {
            idx += 1; ops = common.parseIntOr(i64, common.argSlice(args[idx]), 10_000_000);
        } else if (std.mem.eql(u8, a, "--seed") and idx + 1 < args.len) {
            idx += 1; seed = common.parseIntOr(u32, common.argSlice(args[idx]), 42);
        }
    }

    const alloc = std.heap.page_allocator;
    const uvals = alloc.alignedAlloc(u32, .@"64", U_N) catch unreachable;
    const ubits = alloc.alignedAlloc(u64, .@"64", U_N / 64) catch unreachable;
    const svals = alloc.alignedAlloc(u32, .@"64", S_N) catch unreachable;
    const sbits = alloc.alignedAlloc(u64, .@"64", S_N / 64) catch unreachable;
    defer alloc.free(uvals);
    defer alloc.free(ubits);
    defer alloc.free(svals);
    defer alloc.free(sbits);

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var acc: u32 = 0;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        acc = runUnchainedChurn(ops, seed, uvals, ubits, svals, sbits);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        acc = runUnchainedChurn(ops, seed, uvals, ubits, svals, sbits);
        i_ns[it] = common.nowNs() - t0;
    }

    var chk_buf: [32]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{x:0>8}", .{acc}) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
