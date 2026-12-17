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
        if (i != 0) { buf[pos] = ','; pos += 1; }
        pos += (std.fmt.bufPrint(buf[pos..], "{d}", .{ns}) catch unreachable).len;
    }
    pos += (std.fmt.bufPrint(buf[pos..], "\nITER_NS=", .{}) catch unreachable).len;
    for (iter_ns, 0..) |ns, i| {
        if (i != 0) { buf[pos] = ','; pos += 1; }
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
