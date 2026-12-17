const std = @import("std");
const common = @import("common.zig");

const CTRL_EMPTY: i8 = -128; // 0x80
const CTRL_DELETED: i8 = -2; // 0xFE
const V16 = @Vector(16, i8);

inline fn hashU64(k_in: u64) u64 {
    var k = k_in;
    k ^= k >> 33;
    k *%= 0xff51afd7ed558ccd;
    k ^= k >> 33;
    k *%= 0xc4ceb9fe1a85ec53;
    return k ^ (k >> 33);
}

inline fn hashBytes(s: []const u8) u64 {
    var h: u64 = 0xcbf29ce484222325;
    for (s) |c| {
        h ^= c;
        h *%= 0x100000001b3;
    }
    return h ^ (h >> 32);
}

// ---- SwissTable u64 -> u32 ----
const U64Slot = struct {
    key: u64,
    val: u32,
};

const U64Map = struct {
    heap: *common.HeapCache,
    ctrl: []align(64) i8,
    slots: []align(64) U64Slot,
    mask: usize,
    cap: usize,
    len: usize,
    growth_left: usize,

    fn init(heap: *common.HeapCache, cap: usize) U64Map {
        const ctrl = heap.alloc(i8, cap + 16);
        @memset(ctrl, CTRL_EMPTY);
        const slots = heap.alloc(U64Slot, cap);
        return .{
            .heap = heap,
            .ctrl = ctrl,
            .slots = slots,
            .mask = cap - 1,
            .cap = cap,
            .len = 0,
            .growth_left = (cap * 7) / 8,
        };
    }

    fn deinit(self: *U64Map) void {
        self.heap.free(i8, self.ctrl);
        self.heap.free(U64Slot, self.slots);
    }

    inline fn setCtrl(self: *U64Map, i: usize, c: i8) void {
        self.ctrl[i] = c;
        if (i < 16) self.ctrl[i + self.cap] = c;
    }

    fn rehash(self: *U64Map, new_cap: usize) void {
        var nm = U64Map.init(self.heap, new_cap);
        for (0..self.cap) |i| {
            if (self.ctrl[i] >= 0) {
                nm.insert(self.slots[i].key, self.slots[i].val);
            }
        }
        self.deinit();
        self.* = nm;
    }

    inline fn insert(self: *U64Map, key: u64, val: u32) void {
        if (self.growth_left == 0) {
            const next = if (self.len * 2 > self.cap) self.cap * 2 else self.cap;
            self.rehash(next);
        }
        const h = hashU64(key);
        const h2: i8 = @intCast(h & 0x7F);
        const vh2: V16 = @splat(h2);
        const vempty: V16 = @splat(CTRL_EMPTY);
        const vdel: V16 = @splat(CTRL_DELETED);
        var pos: usize = @intCast((h >> 7) & self.mask);
        var first_del: usize = std.math.maxInt(usize);

        while (true) {
            const g: V16 = self.ctrl[pos..][0..16].*;
            var match: u16 = @bitCast(g == vh2);
            while (match != 0) {
                const bit: usize = @ctz(match);
                const idx = (pos + bit) & self.mask;
                if (self.slots[idx].key == key) {
                    self.slots[idx].val = val;
                    return;
                }
                match &= match - 1;
            }
            const empty: u16 = @bitCast(g == vempty);
            if (first_del == std.math.maxInt(usize)) {
                const del: u16 = @bitCast(g == vdel);
                if (del != 0) first_del = (pos + @ctz(del)) & self.mask;
            }
            if (empty != 0) {
                const target = if (first_del != std.math.maxInt(usize))
                    first_del
                else
                    (pos + @ctz(empty)) & self.mask;
                if (self.ctrl[target] == CTRL_EMPTY) self.growth_left -= 1;
                self.setCtrl(target, h2);
                self.slots[target] = .{ .key = key, .val = val };
                self.len += 1;
                return;
            }
            pos = (pos + 16) & self.mask;
        }
    }

    inline fn get(self: *const U64Map, key: u64) ?u32 {
        const h = hashU64(key);
        const h2: i8 = @intCast(h & 0x7F);
        const vh2: V16 = @splat(h2);
        const vempty: V16 = @splat(CTRL_EMPTY);
        var pos: usize = @intCast((h >> 7) & self.mask);

        while (true) {
            const g: V16 = self.ctrl[pos..][0..16].*;
            var match: u16 = @bitCast(g == vh2);
            while (match != 0) {
                const bit: usize = @ctz(match);
                const idx = (pos + bit) & self.mask;
                if (self.slots[idx].key == key) return self.slots[idx].val;
                match &= match - 1;
            }
            const empty: u16 = @bitCast(g == vempty);
            if (empty != 0) return null;
            pos = (pos + 16) & self.mask;
        }
    }

    inline fn delete(self: *U64Map, key: u64) void {
        const h = hashU64(key);
        const h2: i8 = @intCast(h & 0x7F);
        const vh2: V16 = @splat(h2);
        const vempty: V16 = @splat(CTRL_EMPTY);
        var pos: usize = @intCast((h >> 7) & self.mask);

        while (true) {
            const g: V16 = self.ctrl[pos..][0..16].*;
            var match: u16 = @bitCast(g == vh2);
            while (match != 0) {
                const bit: usize = @ctz(match);
                const idx = (pos + bit) & self.mask;
                if (self.slots[idx].key == key) {
                    self.setCtrl(idx, CTRL_DELETED);
                    self.len -= 1;
                    return;
                }
                match &= match - 1;
            }
            const empty: u16 = @bitCast(g == vempty);
            if (empty != 0) return;
            pos = (pos + 16) & self.mask;
        }
    }
};

// ---- SwissTable string -> u32 ----
const StrSlot = struct {
    ptr: [*]const u8,
    len: u32,
    val: u32,
};

const StrMap = struct {
    heap: *common.HeapCache,
    ctrl: []align(64) i8,
    slots: []align(64) StrSlot,
    mask: usize,
    cap: usize,
    len: usize,
    growth_left: usize,

    fn init(heap: *common.HeapCache, cap: usize) StrMap {
        const ctrl = heap.alloc(i8, cap + 16);
        @memset(ctrl, CTRL_EMPTY);
        const slots = heap.alloc(StrSlot, cap);
        return .{
            .heap = heap,
            .ctrl = ctrl,
            .slots = slots,
            .mask = cap - 1,
            .cap = cap,
            .len = 0,
            .growth_left = (cap * 7) / 8,
        };
    }

    fn deinit(self: *StrMap) void {
        self.heap.free(i8, self.ctrl);
        self.heap.free(StrSlot, self.slots);
    }

    inline fn setCtrl(self: *StrMap, i: usize, c: i8) void {
        self.ctrl[i] = c;
        if (i < 16) self.ctrl[i + self.cap] = c;
    }

    fn rehash(self: *StrMap, new_cap: usize) void {
        var nm = StrMap.init(self.heap, new_cap);
        for (0..self.cap) |i| {
            if (self.ctrl[i] >= 0) {
                const sl = self.slots[i];
                nm.insert(sl.ptr[0..sl.len], sl.val);
            }
        }
        self.deinit();
        self.* = nm;
    }

    inline fn insert(self: *StrMap, s: []const u8, val: u32) void {
        if (self.growth_left == 0) {
            const next = if (self.len * 2 > self.cap) self.cap * 2 else self.cap;
            self.rehash(next);
        }
        const h = hashBytes(s);
        const h2: i8 = @intCast(h & 0x7F);
        const vh2: V16 = @splat(h2);
        const vempty: V16 = @splat(CTRL_EMPTY);
        const vdel: V16 = @splat(CTRL_DELETED);
        var pos: usize = @intCast((h >> 7) & self.mask);
        var first_del: usize = std.math.maxInt(usize);

        while (true) {
            const g: V16 = self.ctrl[pos..][0..16].*;
            var match: u16 = @bitCast(g == vh2);
            while (match != 0) {
                const bit: usize = @ctz(match);
                const idx = (pos + bit) & self.mask;
                const sl = &self.slots[idx];
                if (sl.len == s.len and std.mem.eql(u8, sl.ptr[0..sl.len], s)) {
                    sl.val = val;
                    return;
                }
                match &= match - 1;
            }
            const empty: u16 = @bitCast(g == vempty);
            if (first_del == std.math.maxInt(usize)) {
                const del: u16 = @bitCast(g == vdel);
                if (del != 0) first_del = (pos + @ctz(del)) & self.mask;
            }
            if (empty != 0) {
                const target = if (first_del != std.math.maxInt(usize))
                    first_del
                else
                    (pos + @ctz(empty)) & self.mask;
                if (self.ctrl[target] == CTRL_EMPTY) self.growth_left -= 1;
                self.setCtrl(target, h2);
                self.slots[target] = .{ .ptr = s.ptr, .len = @intCast(s.len), .val = val };
                self.len += 1;
                return;
            }
            pos = (pos + 16) & self.mask;
        }
    }

    inline fn get(self: *const StrMap, s: []const u8) ?u32 {
        const h = hashBytes(s);
        const h2: i8 = @intCast(h & 0x7F);
        const vh2: V16 = @splat(h2);
        const vempty: V16 = @splat(CTRL_EMPTY);
        var pos: usize = @intCast((h >> 7) & self.mask);

        while (true) {
            const g: V16 = self.ctrl[pos..][0..16].*;
            var match: u16 = @bitCast(g == vh2);
            while (match != 0) {
                const bit: usize = @ctz(match);
                const idx = (pos + bit) & self.mask;
                const sl = self.slots[idx];
                if (sl.len == s.len and std.mem.eql(u8, sl.ptr[0..sl.len], s)) return sl.val;
                match &= match - 1;
            }
            const empty: u16 = @bitCast(g == vempty);
            if (empty != 0) return null;
            pos = (pos + 16) & self.mask;
        }
    }

    inline fn delete(self: *StrMap, s: []const u8) void {
        const h = hashBytes(s);
        const h2: i8 = @intCast(h & 0x7F);
        const vh2: V16 = @splat(h2);
        const vempty: V16 = @splat(CTRL_EMPTY);
        var pos: usize = @intCast((h >> 7) & self.mask);

        while (true) {
            const g: V16 = self.ctrl[pos..][0..16].*;
            var match: u16 = @bitCast(g == vh2);
            while (match != 0) {
                const bit: usize = @ctz(match);
                const idx = (pos + bit) & self.mask;
                const sl = self.slots[idx];
                if (sl.len == s.len and std.mem.eql(u8, sl.ptr[0..sl.len], s)) {
                    self.setCtrl(idx, CTRL_DELETED);
                    self.len -= 1;
                    return;
                }
                match &= match - 1;
            }
            const empty: u16 = @bitCast(g == vempty);
            if (empty != 0) return;
            pos = (pos + 16) & self.mask;
        }
    }
};

const STR_POOL_N: usize = 262144;

const StrPool = struct {
    buf: []u8,
    ptrs: [][*]const u8,
    lens: []u32,

    fn init(seed: u32) StrPool {
        const alloc = std.heap.page_allocator;
        const buf = alloc.alloc(u8, STR_POOL_N * 24) catch unreachable;
        const ptrs = alloc.alloc([*]const u8, STR_POOL_N) catch unreachable;
        const lens = alloc.alloc(u32, STR_POOL_N) catch unreachable;

        var st: u32 = seed ^ 0xCAFEBABE;
        var off: usize = 0;
        const hex = "0123456789abcdef";
        for (0..STR_POOL_N) |i| {
            const r = common.splitmix32(&st);
            const start = off;
            buf[off] = 'k';
            buf[off + 1] = '_';
            buf[off + 2] = hex[(r >> 28) & 0xF];
            buf[off + 3] = hex[(r >> 24) & 0xF];
            buf[off + 4] = hex[(r >> 20) & 0xF];
            buf[off + 5] = hex[(r >> 16) & 0xF];
            buf[off + 6] = hex[(r >> 12) & 0xF];
            buf[off + 7] = hex[(r >> 8) & 0xF];
            buf[off + 8] = hex[(r >> 4) & 0xF];
            buf[off + 9] = hex[r & 0xF];
            buf[off + 10] = '_';
            off += 11;
            const lo = i & 0xFF;
            if (lo >= 16) {
                buf[off] = hex[lo >> 4];
                buf[off + 1] = hex[lo & 0xF];
                off += 2;
            } else {
                buf[off] = hex[lo];
                off += 1;
            }
            const len = off - start;
            buf[off] = 0;
            off += 1;
            ptrs[i] = buf.ptr + start;
            lens[i] = @intCast(len);
        }
        return .{ .buf = buf, .ptrs = ptrs, .lens = lens };
    }

    fn deinit(self: *StrPool) void {
        std.heap.page_allocator.free(self.buf);
        std.heap.page_allocator.free(self.ptrs);
        std.heap.page_allocator.free(self.lens);
    }
};

fn runChurn(heap: *common.HeapCache, ops: i64, seed: u32, pool: *const StrPool) u32 {
    const half: usize = @intCast(@divTrunc(ops, 2));
    var st: u32 = seed;
    var acc: u32 = 0;

    // Phase A: u64 -> u32
    var umap = U64Map.init(heap, 1 << 19);
    for (0..half) |_| {
        const r = common.splitmix32(&st);
        const idx: u64 = r & 0x7FFFF;
        const key: u64 = (idx << 20) | (idx ^ 0x5A5A5);
        const act = (r >> 30) & 3;
        if (act < 2) {
            umap.insert(key, r);
        } else if (act == 2) {
            if (umap.get(key)) |v| acc +%= v;
        } else {
            umap.delete(key);
        }
    }
    for (0..umap.cap) |i| {
        if (umap.ctrl[i] >= 0) acc +%= umap.slots[i].val;
    }
    umap.deinit();

    // Phase B: short string -> u32
    var smap = StrMap.init(heap, 1 << 18);
    for (0..half) |_| {
        const r = common.splitmix32(&st);
        const idx: usize = r & 0x3FFFF;
        const act = (r >> 30) & 3;
        const k = pool.ptrs[idx][0..pool.lens[idx]];
        if (act < 2) {
            smap.insert(k, r);
        } else if (act == 2) {
            if (smap.get(k)) |v| acc +%= v;
        } else {
            smap.delete(k);
        }
    }
    for (0..smap.cap) |i| {
        if (smap.ctrl[i] >= 0) acc +%= smap.slots[i].val;
    }
    smap.deinit();

    return acc;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 5;
    var ops: i64 = 10_000_000;
    var seed: u32 = 42;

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
        } else if (std.mem.eql(u8, a, "--ops") and i + 1 < args.len) {
            i += 1;
            ops = common.parseIntOr(i64, common.argSlice(args[i]), ops);
        } else if (std.mem.eql(u8, a, "--seed") and i + 1 < args.len) {
            i += 1;
            seed = common.parseIntOr(u32, common.argSlice(args[i]), seed);
        }
    }

    var pool = StrPool.init(seed);
    defer pool.deinit();

    var heap = common.HeapCache{};
    defer heap.deinit();

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var acc: u32 = 0;

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        acc = runChurn(&heap, ops, seed, &pool);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        acc = runChurn(&heap, ops, seed, &pool);
        i_ns[it] = common.nowNs() - t0;
    }

    var chk_buf: [32]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{x:0>8}", .{acc}) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
