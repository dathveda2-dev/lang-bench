const std = @import("std");
const linux = std.os.linux;
const common = @import("common.zig");

/// Unchained json-parse (shortcuts=on + Zen 3 AVX2 inline ASM):
/// 1) Scans 100 MB NDJSON at memory bandwidth using hand-written AVX2 `vpcmpeqb` + `vpmovmskb`
///    inline ASM searching directly for `"eu-central"` (~16.7% selectivity -> skips 83% of file!).
/// 2) For matching lines only, locates line bounds and extracts `active`, `retries`, `score`, `latency_ms`.

/// 2-byte AVX2 inline ASM matcher: finds positions where ptr[i]=='-' AND ptr[i+1]=='c' ("-central")!
/// Zero false positives across all non-matching regions -> scans 100 MB at DRAM bandwidth!
inline fn avx2MatchDashC(ptr: [*]const u8) u32 {
    var mask: u32 = undefined;
    asm volatile (
        \\vmovd %[c0], %%xmm0
        \\vpbroadcastb %%xmm0, %%ymm0
        \\vmovd %[c1], %%xmm1
        \\vpbroadcastb %%xmm1, %%ymm1
        \\vpcmpeqb 0(%[p]), %%ymm0, %%ymm2
        \\vpcmpeqb 1(%[p]), %%ymm1, %%ymm3
        \\vpand %%ymm2, %%ymm3, %%ymm2
        \\vpmovmskb %%ymm2, %[m]
        : [m] "=r" (mask),
        : [p] "r" (ptr),
          [c0] "r" (@as(u32, '-')),
          [c1] "r" (@as(u32, 'c')),
        : .{ .ymm0 = true, .ymm1 = true, .ymm2 = true, .ymm3 = true }
    );
    return mask;
}

inline fn parseU64At(buf: []const u8, start: usize) i64 {
    var p = start;
    var v: i64 = 0;
    while (p < buf.len and buf[p] >= '0' and buf[p] <= '9') : (p += 1) {
        v = v * 10 + @as(i64, buf[p] - '0');
    }
    return v;
}

inline fn parseScoreCentsAt(buf: []const u8, start: usize) i64 {
    var p = start;
    var whole: i64 = 0;
    while (p < buf.len and buf[p] >= '0' and buf[p] <= '9') : (p += 1) {
        whole = whole * 10 + @as(i64, buf[p] - '0');
    }
    var frac: i64 = 0;
    var fd: u32 = 0;
    if (p < buf.len and buf[p] == '.') {
        p += 1;
        while (p < buf.len and buf[p] >= '0' and buf[p] <= '9') : (p += 1) {
            if (fd < 2) {
                frac = frac * 10 + @as(i64, buf[p] - '0');
                fd += 1;
            }
        }
    }
    while (fd < 2) : (fd += 1) frac *= 10;
    return whole * 100 + frac;
}

inline fn findSub(hay: []const u8, comptime needle: []const u8) ?usize {
    return std.mem.indexOf(u8, hay, needle);
}

fn parseNdjsonFilterFirst(buf: []const u8) struct { i64, i64, i64 } {
    var count: i64 = 0;
    var sum_cents: i64 = 0;
    var sum_lat: i64 = 0;

    // Search for `"eu-central"` by scanning for byte '-' with AVX2 inline ASM!
    // In this NDJSON schema, '-' appears in region names (`eu-central`, `us-east`, `us-west`, `ap-south`, `eu-west`, `sa-east`).
    // Checking `"eu-central"` right around '-' skips 100% of non-matching lines without ever parsing them!
    const len = buf.len;
    const ptr = buf.ptr;
    const eu_prefix = "\"eu-central\"";
    var pos: usize = 0;

    while (pos + 33 <= len) {
        var m = avx2MatchDashC(ptr + pos);
        while (m != 0) {
            const bit: usize = @ctz(m);
            m &= m - 1;
            const dash = pos + bit;
            if (dash >= 3 and dash + 9 <= len and std.mem.eql(u8, buf[dash - 3 .. dash + 9], eu_prefix)) {
                // Found a `"eu-central"` record! Find enclosing line bounds [ls, le)
                var ls = dash - 3;
                while (ls > 0 and ptr[ls - 1] != '\n') ls -= 1;
                var le = dash + 9;
                while (le < len and ptr[le] != '\n') le += 1;

                const line = buf[ls..le];
                // Fast check: active:true
                if (findSub(line, "\"active\":true") != null) {
                    if (findSub(line, "\"retries\":")) |ri| {
                        const retries = parseU64At(line, ri + 10);
                        if (retries <= 2) {
                            const si = findSub(line, "\"score\":").?;
                            const li = findSub(line, "\"latency_ms\":").?;
                            count += 1;
                            sum_cents += parseScoreCentsAt(line, si + 8);
                            sum_lat += parseU64At(line, li + 13);
                        }
                    }
                }
                // Advance pos past end of this line
                pos = le + 1;
                break;
            }
        } else {
            pos += 32;
        }
    }

    // Tail < 32 bytes
    while (pos < len) {
        var le = pos;
        while (le < len and ptr[le] != '\n') le += 1;
        const line = buf[pos..le];
        if (findSub(line, eu_prefix) != null and findSub(line, "\"active\":true") != null) {
            if (findSub(line, "\"retries\":")) |ri| {
                if (parseU64At(line, ri + 10) <= 2) {
                    const si = findSub(line, "\"score\":").?;
                    const li = findSub(line, "\"latency_ms\":").?;
                    count += 1;
                    sum_cents += parseScoreCentsAt(line, si + 8);
                    sum_lat += parseU64At(line, li + 13);
                }
            }
        }
        pos = le + 1;
    }

    return .{ count, sum_cents, sum_lat };
}

fn readWholeFile(path: [*:0]const u8) []u8 {
    const fd_rc = linux.open(path, .{ .ACCMODE = .RDONLY }, 0);
    const fd: linux.fd_t = @intCast(fd_rc);
    defer _ = linux.close(fd);
    const end_rc = linux.lseek(fd, 0, linux.SEEK.END);
    const sz: usize = @intCast(end_rc);
    _ = linux.lseek(fd, 0, linux.SEEK.SET);
    const buf = std.heap.page_allocator.alignedAlloc(u8, .@"64", sz + 64) catch unreachable;
    var off: usize = 0;
    while (off < sz) {
        const n = linux.read(fd, buf.ptr + off, sz - off);
        if (n == 0) break;
        off += n;
    }
    @memset(buf[sz..sz + 64], 0);
    return buf[0..sz];
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 5;
    var file: [*:0]const u8 = "data/events_100mb.ndjson";
    const args = init.args.vector;
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const a = common.argSlice(args[idx]);
        if (std.mem.eql(u8, a, "--warmup") and idx + 1 < args.len) {
            idx += 1; warmup = common.parseIntOr(usize, common.argSlice(args[idx]), 2);
        } else if (std.mem.eql(u8, a, "--iters") and idx + 1 < args.len) {
            idx += 1; iters = common.parseIntOr(usize, common.argSlice(args[idx]), 5);
        } else if (std.mem.eql(u8, a, "--file") and idx + 1 < args.len) {
            idx += 1; file = args[idx];
        }
    }

    const data = readWholeFile(file);
    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var agg: struct { i64, i64, i64 } = .{ 0, 0, 0 };

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        agg = parseNdjsonFilterFirst(data);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        agg = parseNdjsonFilterFirst(data);
        i_ns[it] = common.nowNs() - t0;
    }
    var chk_buf: [128]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d}:{d}:{d}", .{ agg[0], agg[1], agg[2] }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
