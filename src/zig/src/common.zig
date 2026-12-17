const std = @import("std");
const linux = std.os.linux;

pub inline fn nowNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC_RAW, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

pub inline fn splitmix32(state: *u32) u32 {
    state.* +%= 0x9e3779b9;
    var z: u32 = state.*;
    z = (z ^ (z >> 16)) *% 0x85ebca6b;
    z = (z ^ (z >> 13)) *% 0xc2b2ae35;
    return z ^ (z >> 16);
}

pub fn writeStdout(data: []const u8) void {
    var off: usize = 0;
    while (off < data.len) {
        const rc = linux.write(linux.STDOUT_FILENO, data.ptr + off, data.len - off);
        const err = linux.errno(rc);
        if (err == .INTR) continue;
        if (err != .SUCCESS) break;
        off += rc;
    }
}

pub fn printTimings(checksum: []const u8, warmup_ns: []const u64, iter_ns: []const u64) void {
    var buf: [8192]u8 = undefined;
    var pos: usize = 0;

    pos += (std.fmt.bufPrint(buf[pos..], "CHECKSUM={s}\nWARMUP_NS=", .{checksum}) catch unreachable).len;
    for (warmup_ns, 0..) |ns, i| {
        if (i != 0) {
            buf[pos] = ',';
            pos += 1;
        }
        pos += (std.fmt.bufPrint(buf[pos..], "{d}", .{ns}) catch unreachable).len;
    }
    pos += (std.fmt.bufPrint(buf[pos..], "\nITER_NS=", .{}) catch unreachable).len;
    for (iter_ns, 0..) |ns, i| {
        if (i != 0) {
            buf[pos] = ',';
            pos += 1;
        }
        pos += (std.fmt.bufPrint(buf[pos..], "{d}", .{ns}) catch unreachable).len;
    }
    buf[pos] = '\n';
    pos += 1;
    writeStdout(buf[0..pos]);
}

pub fn argSlice(z: [*:0]const u8) []const u8 {
    return std.mem.sliceTo(z, 0);
}

pub fn parseIntOr(comptime T: type, s: []const u8, default: T) T {
    return std.fmt.parseInt(T, s, 10) catch default;
}

pub inline fn futexWait(addr: *const std.atomic.Value(u32), expected: u32) void {
    _ = linux.futex_4arg(&addr.raw, .{ .cmd = .WAIT, .private = true }, expected, null);
}

pub inline fn futexWakeAll(addr: *const std.atomic.Value(u32)) void {
    _ = linux.futex_3arg(&addr.raw, .{ .cmd = .WAKE, .private = true }, std.math.maxInt(i32));
}

/// Lightweight 64-byte-aligned page-cache allocator (single-threaded) that retains
/// freed mmap chunks across iterations just like glibc/jemalloc heap caching,
/// eliminating redundant kernel mmap/munmap syscalls and soft page faults.
pub const HeapCache = struct {
    const MAX_CACHED = 32;
    const Entry = struct {
        ptr: [*]align(64) u8,
        cap: usize,
    };

    free_list: [MAX_CACHED]Entry = undefined,
    free_count: usize = 0,
    active: [MAX_CACHED]Entry = undefined,
    active_count: usize = 0,

    pub fn alloc(self: *HeapCache, comptime T: type, n: usize) []align(64) T {
        const need = std.mem.alignForward(usize, n * @sizeOf(T), 64);
        var best_idx: ?usize = null;
        var best_cap: usize = std.math.maxInt(usize);
        for (0..self.free_count) |i| {
            const c = self.free_list[i].cap;
            if (c >= need and c < best_cap and c <= need + (need >> 1) + 4096) {
                best_cap = c;
                best_idx = i;
            }
        }
        const entry = if (best_idx) |idx| blk: {
            const e = self.free_list[idx];
            self.free_count -= 1;
            self.free_list[idx] = self.free_list[self.free_count];
            break :blk e;
        } else blk: {
            const raw = std.heap.page_allocator.alignedAlloc(u8, .@"64", need) catch unreachable;
            break :blk Entry{ .ptr = raw.ptr, .cap = need };
        };

        if (self.active_count < MAX_CACHED) {
            self.active[self.active_count] = entry;
            self.active_count += 1;
        }
        const typed: [*]align(64) T = @ptrCast(entry.ptr);
        return typed[0..n];
    }

    pub fn free(self: *HeapCache, comptime T: type, slice: []align(64) T) void {
        const raw_ptr: [*]align(64) u8 = @ptrCast(slice.ptr);
        var true_cap = std.mem.alignForward(usize, slice.len * @sizeOf(T), 64);
        for (0..self.active_count) |i| {
            if (self.active[i].ptr == raw_ptr) {
                true_cap = self.active[i].cap;
                self.active_count -= 1;
                self.active[i] = self.active[self.active_count];
                break;
            }
        }
        if (self.free_count < MAX_CACHED) {
            self.free_list[self.free_count] = .{ .ptr = raw_ptr, .cap = true_cap };
            self.free_count += 1;
        } else {
            std.heap.page_allocator.free(raw_ptr[0..true_cap]);
        }
    }

    pub fn deinit(self: *HeapCache) void {
        for (0..self.free_count) |i| {
            std.heap.page_allocator.free(self.free_list[i].ptr[0..self.free_list[i].cap]);
        }
        self.free_count = 0;
    }
};
