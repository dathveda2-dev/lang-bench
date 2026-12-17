const std = @import("std");
const common = @import("common.zig");

const Node = struct {
    left: ?*Node,
    right: ?*Node,
};

fn makeTree(cursor: *[*]Node, depth: u32) *Node {
    const n = &cursor.*[0];
    cursor.* += 1;
    if (depth > 1) {
        n.left = makeTree(cursor, depth - 1);
        n.right = makeTree(cursor, depth - 1);
    } else if (depth == 1) {
        const l = &cursor.*[0];
        const r = &cursor.*[1];
        cursor.* += 2;
        l.left = null;
        l.right = null;
        r.left = null;
        r.right = null;
        n.left = l;
        n.right = r;
    } else {
        n.left = null;
        n.right = null;
    }
    return n;
}

fn checkTree(n_in: *const Node) i64 {
    var acc: i64 = 1;
    var cur = n_in;
    while (cur.left) |left| {
        acc += 1 + checkTree(left);
        cur = cur.right.?;
    }
    return acc;
}

fn runBinaryTrees(heap: *common.HeapCache, max_depth_in: u32) i64 {
    const min_depth: u32 = 4;
    const max_depth: u32 = if (max_depth_in < min_depth + 2) min_depth + 2 else max_depth_in;
    const stretch_depth = max_depth + 1;

    const stretch_buf = heap.alloc(Node, (@as(usize, 1) << @intCast(stretch_depth + 1)) - 1);
    var stretch_cur: [*]Node = stretch_buf.ptr;
    var total: i64 = checkTree(makeTree(&stretch_cur, stretch_depth));
    heap.free(Node, stretch_buf);

    const max_nodes = (@as(usize, 1) << @intCast(max_depth + 1)) - 1;
    const long_buf = heap.alloc(Node, max_nodes);
    defer heap.free(Node, long_buf);
    var long_cur: [*]Node = long_buf.ptr;
    const long_lived = makeTree(&long_cur, max_depth);

    const scratch_buf = heap.alloc(Node, max_nodes);
    defer heap.free(Node, scratch_buf);

    var depth: u32 = min_depth;
    while (depth <= max_depth) : (depth += 2) {
        const iterations: usize = @as(usize, 1) << @intCast(max_depth - depth + min_depth);
        var sum: i64 = 0;
        for (0..iterations) |_| {
            var cur: [*]Node = scratch_buf.ptr;
            sum += checkTree(makeTree(&cur, depth));
        }
        total += sum;
    }

    total += checkTree(long_lived);
    return total;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 5;
    var depth: u32 = 21;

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
        } else if (std.mem.eql(u8, a, "--depth") and i + 1 < args.len) {
            i += 1;
            depth = common.parseIntOr(u32, common.argSlice(args[i]), depth);
        }
    }

    var heap = common.HeapCache{};
    defer heap.deinit();

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var total: i64 = 0;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        total = runBinaryTrees(&heap, depth);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        total = runBinaryTrees(&heap, depth);
        i_ns[it] = common.nowNs() - t0;
    }

    var chk_buf: [64]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d}", .{total}) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
