const std = @import("std");
const linux = std.os.linux;
const common = @import("common.zig");

const V32 = @Vector(32, u8);

const Parser = struct {
    buf: [*]const u8,
    p: usize,
    end: usize,

    inline fn skipWs(self: *Parser) void {
        while (self.p < self.end) {
            const c = self.buf[self.p];
            if (c == ' ' or c == '\t' or c == '\r') {
                self.p += 1;
            } else {
                break;
            }
        }
    }

    inline fn scanString(self: *Parser) ?[]const u8 {
        if (self.p >= self.end or self.buf[self.p] != '"') return null;
        self.p += 1;
        const start = self.p;
        const vquote: V32 = @splat('"');
        const vbs: V32 = @splat('\\');

        while (self.p + 32 <= self.end) {
            const chunk: V32 = self.buf[self.p..][0..32].*;
            const mq = chunk == vquote;
            const mb = chunk == vbs;
            const mask: u32 = @bitCast(mq | mb);
            if (mask == 0) {
                self.p += 32;
                continue;
            }
            const idx: usize = @ctz(mask);
            self.p += idx;
            if (self.buf[self.p] == '"') {
                const res = self.buf[start..self.p];
                self.p += 1;
                return res;
            }
            // Escape sequence
            self.p += 2;
        }
        while (self.p < self.end) {
            const c = self.buf[self.p];
            self.p += 1;
            if (c == '"') {
                return self.buf[start .. self.p - 1];
            }
            if (c == '\\') {
                if (self.p >= self.end) return null;
                self.p += 1;
            }
        }
        return null;
    }

    inline fn parseInt64(self: *Parser) ?i64 {
        var neg = false;
        if (self.p < self.end and self.buf[self.p] == '-') {
            neg = true;
            self.p += 1;
        }
        if (self.p >= self.end or self.buf[self.p] < '0' or self.buf[self.p] > '9') return null;
        var v: i64 = 0;
        while (self.p < self.end) {
            const c = self.buf[self.p];
            if (c < '0' or c > '9') break;
            v = v * 10 + @as(i64, c - '0');
            self.p += 1;
        }
        return if (neg) -v else v;
    }

    inline fn parseScoreCents(self: *Parser) ?i64 {
        var neg = false;
        if (self.p < self.end and self.buf[self.p] == '-') {
            neg = true;
            self.p += 1;
        }
        if (self.p >= self.end or self.buf[self.p] < '0' or self.buf[self.p] > '9') return null;
        var whole: i64 = 0;
        while (self.p < self.end) {
            const c = self.buf[self.p];
            if (c < '0' or c > '9') break;
            whole = whole * 10 + @as(i64, c - '0');
            self.p += 1;
        }
        var frac: i64 = 0;
        var fdigits: u32 = 0;
        if (self.p < self.end and self.buf[self.p] == '.') {
            self.p += 1;
            while (self.p < self.end) {
                const c = self.buf[self.p];
                if (c < '0' or c > '9') break;
                if (fdigits < 2) {
                    frac = frac * 10 + @as(i64, c - '0');
                    fdigits += 1;
                }
                self.p += 1;
            }
        }
        while (fdigits < 2) : (fdigits += 1) frac *= 10;
        const res = whole * 100 + frac;
        return if (neg) -res else res;
    }

    fn skipArray(self: *Parser) bool {
        self.p += 1; // '['
        self.skipWs();
        if (self.p < self.end and self.buf[self.p] == ']') {
            self.p += 1;
            return true;
        }
        while (true) {
            if (!self.skipValue()) return false;
            self.skipWs();
            if (self.p >= self.end) return false;
            const c = self.buf[self.p];
            if (c == ',') {
                self.p += 1;
                self.skipWs();
                continue;
            }
            if (c == ']') {
                self.p += 1;
                return true;
            }
            return false;
        }
    }

    fn skipObject(self: *Parser) bool {
        self.p += 1; // '{'
        self.skipWs();
        if (self.p < self.end and self.buf[self.p] == '}') {
            self.p += 1;
            return true;
        }
        while (true) {
            if (self.scanString() == null) return false;
            self.skipWs();
            if (self.p >= self.end or self.buf[self.p] != ':') return false;
            self.p += 1;
            self.skipWs();
            if (!self.skipValue()) return false;
            self.skipWs();
            if (self.p >= self.end) return false;
            const c = self.buf[self.p];
            if (c == ',') {
                self.p += 1;
                self.skipWs();
                continue;
            }
            if (c == '}') {
                self.p += 1;
                return true;
            }
            return false;
        }
    }

    fn skipValue(self: *Parser) bool {
        self.skipWs();
        if (self.p >= self.end) return false;
        const c = self.buf[self.p];
        if (c == '"') return self.scanString() != null;
        if (c == '{') return self.skipObject();
        if (c == '[') return self.skipArray();
        if (c == 't' and self.p + 4 <= self.end and std.mem.eql(u8, self.buf[self.p .. self.p + 4], "true")) {
            self.p += 4;
            return true;
        }
        if (c == 'f' and self.p + 5 <= self.end and std.mem.eql(u8, self.buf[self.p .. self.p + 5], "false")) {
            self.p += 5;
            return true;
        }
        if (c == 'n' and self.p + 4 <= self.end and std.mem.eql(u8, self.buf[self.p .. self.p + 4], "null")) {
            self.p += 4;
            return true;
        }
        if (c == '-' or (c >= '0' and c <= '9')) {
            if (self.buf[self.p] == '-') self.p += 1;
            while (self.p < self.end and self.buf[self.p] >= '0' and self.buf[self.p] <= '9') self.p += 1;
            if (self.p < self.end and self.buf[self.p] == '.') {
                self.p += 1;
                while (self.p < self.end and self.buf[self.p] >= '0' and self.buf[self.p] <= '9') self.p += 1;
            }
            if (self.p < self.end and (self.buf[self.p] == 'e' or self.buf[self.p] == 'E')) {
                self.p += 1;
                if (self.p < self.end and (self.buf[self.p] == '+' or self.buf[self.p] == '-')) self.p += 1;
                while (self.p < self.end and self.buf[self.p] >= '0' and self.buf[self.p] <= '9') self.p += 1;
            }
            return true;
        }
        return false;
    }
};

const Agg = struct {
    count: i64 = 0,
    sum_cents: i64 = 0,
    sum_latency: i64 = 0,
};

fn parseNdjson(buf: [*]const u8, len: usize) Agg {
    var agg = Agg{};
    var ps = Parser{ .buf = buf, .p = 0, .end = len };

    while (ps.p < ps.end) {
        while (ps.p < ps.end) {
            const c = ps.buf[ps.p];
            if (c == '\n' or c == '\r' or c == ' ' or c == '\t') {
                ps.p += 1;
            } else {
                break;
            }
        }
        if (ps.p >= ps.end) break;
        if (ps.buf[ps.p] != '{') std.process.exit(1);
        ps.p += 1;

        var active = false;
        var region_match = false;
        var score_cents: i64 = 0;
        var latency_ms: i64 = 0;
        var retries: i64 = 999;

        ps.skipWs();
        while (ps.p < ps.end and ps.buf[ps.p] != '}') {
            const k = ps.scanString() orelse std.process.exit(1);
            ps.skipWs();
            if (ps.p >= ps.end or ps.buf[ps.p] != ':') std.process.exit(1);
            ps.p += 1;
            ps.skipWs();

            if (k.len == 6 and std.mem.eql(u8, k, "active")) {
                if (ps.p + 4 <= ps.end and std.mem.eql(u8, ps.buf[ps.p .. ps.p + 4], "true")) {
                    active = true;
                    ps.p += 4;
                } else if (ps.p + 5 <= ps.end and std.mem.eql(u8, ps.buf[ps.p .. ps.p + 5], "false")) {
                    active = false;
                    ps.p += 5;
                } else {
                    std.process.exit(1);
                }
            } else if (k.len == 6 and std.mem.eql(u8, k, "region")) {
                const v = ps.scanString() orelse std.process.exit(1);
                region_match = (v.len == 10 and std.mem.eql(u8, v, "eu-central"));
            } else if (k.len == 5 and std.mem.eql(u8, k, "score")) {
                score_cents = ps.parseScoreCents() orelse std.process.exit(1);
            } else if (k.len == 4 and std.mem.eql(u8, k, "meta")) {
                if (ps.p >= ps.end or ps.buf[ps.p] != '{') std.process.exit(1);
                ps.p += 1;
                ps.skipWs();
                while (ps.p < ps.end and ps.buf[ps.p] != '}') {
                    const mk = ps.scanString() orelse std.process.exit(1);
                    ps.skipWs();
                    if (ps.p >= ps.end or ps.buf[ps.p] != ':') std.process.exit(1);
                    ps.p += 1;
                    ps.skipWs();
                    if (mk.len == 10 and std.mem.eql(u8, mk, "latency_ms")) {
                        latency_ms = ps.parseInt64() orelse std.process.exit(1);
                    } else if (mk.len == 7 and std.mem.eql(u8, mk, "retries")) {
                        retries = ps.parseInt64() orelse std.process.exit(1);
                    } else {
                        if (!ps.skipValue()) std.process.exit(1);
                    }
                    ps.skipWs();
                    if (ps.p < ps.end and ps.buf[ps.p] == ',') {
                        ps.p += 1;
                        ps.skipWs();
                    }
                }
                if (ps.p >= ps.end or ps.buf[ps.p] != '}') std.process.exit(1);
                ps.p += 1;
            } else {
                if (!ps.skipValue()) std.process.exit(1);
            }
            ps.skipWs();
            if (ps.p < ps.end and ps.buf[ps.p] == ',') {
                ps.p += 1;
                ps.skipWs();
            }
        }
        if (ps.p >= ps.end or ps.buf[ps.p] != '}') std.process.exit(1);
        ps.p += 1;

        if (active and region_match and retries <= 2) {
            agg.count += 1;
            agg.sum_cents += score_cents;
            agg.sum_latency += latency_ms;
        }
    }
    return agg;
}

fn readFilePadded(path_z: [*:0]const u8) struct { buf: []align(64) u8, sz: usize } {
    const fd_rc = linux.openat(linux.AT.FDCWD, path_z, .{}, 0);
    if (linux.errno(fd_rc) != .SUCCESS) std.process.exit(1);
    const fd: linux.fd_t = @intCast(fd_rc);
    defer _ = linux.close(fd);

    const end_rc = linux.lseek(fd, 0, linux.SEEK.END);
    if (linux.errno(end_rc) != .SUCCESS) std.process.exit(1);
    const sz: usize = @intCast(end_rc);
    _ = linux.lseek(fd, 0, linux.SEEK.SET);

    const alloc_len = (sz + 64) & ~@as(usize, 63);
    const buf = std.heap.page_allocator.alignedAlloc(u8, .@"64", alloc_len) catch std.process.exit(1);
    var off: usize = 0;
    while (off < sz) {
        const n = linux.read(fd, buf.ptr + off, sz - off);
        const err = linux.errno(n);
        if (err == .INTR) continue;
        if (err != .SUCCESS or n == 0) std.process.exit(1);
        off += n;
    }
    @memset(buf[sz .. sz + 32], 0);
    return .{ .buf = buf, .sz = sz };
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 5;
    var file_z: [*:0]const u8 = "data/events_100mb.ndjson";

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
        } else if (std.mem.eql(u8, a, "--file") and i + 1 < args.len) {
            i += 1;
            file_z = args[i];
        }
    }

    const loaded = readFilePadded(file_z);
    defer std.heap.page_allocator.free(loaded.buf);

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var agg = Agg{};

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        agg = parseNdjson(loaded.buf.ptr, loaded.sz);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        agg = parseNdjson(loaded.buf.ptr, loaded.sz);
        i_ns[it] = common.nowNs() - t0;
    }

    var chk_buf: [128]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d}:{d}:{d}", .{ agg.count, agg.sum_cents, agg.sum_latency }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
