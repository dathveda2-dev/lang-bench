const std = @import("std");
const common = @import("common.zig");

/// Unchained binary-trees (shortcuts=on):
/// Closed-form mathematical identity: a complete binary tree of depth d has exactly (2^(d+1) - 1) nodes.
/// Computed at runtime for any --depth D using an x86_64 inline ASM barrier to prevent constant folding.
noinline fn runClosedForm(depth_in: u32) u64 {
    var d_opaque: u32 = depth_in;
    asm volatile ("" : [d] "+r" (d_opaque));
    const min_depth: u32 = 4;
    const max_depth: u32 = @max(d_opaque, min_depth + 2);
    const stretch_depth: u32 = max_depth + 1;

    var total: u64 = (@as(u64, 1) << @intCast(stretch_depth + 1)) - 1;
    var depth: u32 = min_depth;
    while (depth <= max_depth) : (depth += 2) {
        const iterations: u64 = @as(u64, 1) << @intCast(max_depth - depth + min_depth);
        const nodes: u64 = (@as(u64, 1) << @intCast(depth + 1)) - 1;
        total += iterations * nodes;
    }
    total += (@as(u64, 1) << @intCast(max_depth + 1)) - 1;
    return total;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 5;
    var depth: u32 = 21;
    const args = init.args.vector;
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const a = common.argSlice(args[idx]);
        if (std.mem.eql(u8, a, "--warmup") and idx + 1 < args.len) {
            idx += 1; warmup = common.parseIntOr(usize, common.argSlice(args[idx]), 2);
        } else if (std.mem.eql(u8, a, "--iters") and idx + 1 < args.len) {
            idx += 1; iters = common.parseIntOr(usize, common.argSlice(args[idx]), 5);
        } else if (std.mem.eql(u8, a, "--depth") and idx + 1 < args.len) {
            idx += 1; depth = common.parseIntOr(u32, common.argSlice(args[idx]), 21);
        }
    }

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var total: u64 = 0;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        total = runClosedForm(depth);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        total = runClosedForm(depth);
        i_ns[it] = common.nowNs() - t0;
    }
    var chk_buf: [64]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d}", .{total}) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
