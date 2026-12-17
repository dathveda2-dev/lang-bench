const std = @import("std");
const linux = std.os.linux;
const common = @import("common.zig");

const MAX_FD: usize = 8192;
const RBUF_SZ: usize = 2048;
const WBUF_SZ: usize = 512;

var g_stop = std.atomic.Value(bool).init(false);

fn onSig(_: linux.SIG) callconv(.c) void {
    g_stop.store(true, .release);
}

const Conn = struct {
    fd: linux.fd_t,
    rlen: usize,
    rbuf: [RBUF_SZ]u8,
};

const WorkerArg = struct {
    port: u16,
    ready: *std.atomic.Value(usize),
};

inline fn parseU64Field(body: []const u8, comptime key: []const u8) u64 {
    if (body.len <= key.len) return 0;
    var i: usize = 0;
    while (i + key.len < body.len) : (i += 1) {
        if (body[i] == '"' and std.mem.eql(u8, body[i .. i + key.len], key)) {
            var p = i + key.len;
            while (p < body.len and (body[p] == ' ' or body[p] == ':' or body[p] == '\t')) p += 1;
            if (p >= body.len or body[p] < '0' or body[p] > '9') return 0;
            var v: u64 = 0;
            while (p < body.len and body[p] >= '0' and body[p] <= '9') {
                v = v * 10 + @as(u64, body[p] - '0');
                p += 1;
            }
            return v;
        }
    }
    return 0;
}

inline fn u64ToStr(v_in: u64, dst: [*]u8) usize {
    var v = v_in;
    var tmp: [24]u8 = undefined;
    var n: usize = 0;
    while (true) {
        tmp[n] = @as(u8, @intCast(v % 10)) + '0';
        n += 1;
        v /= 10;
        if (v == 0) break;
    }
    for (0..n) |i| dst[i] = tmp[n - 1 - i];
    return n;
}

inline fn findHeaderEnd(buf: []const u8) ?usize {
    if (buf.len < 4) return null;
    var i: usize = 0;
    while (i + 3 < buf.len) : (i += 1) {
        if (buf[i] == '\r' and buf[i + 1] == '\n' and buf[i + 2] == '\r' and buf[i + 3] == '\n') {
            return i;
        }
    }
    return null;
}

inline fn eqlIgnoreCase15(a: []const u8, comptime b: *const [15]u8) bool {
    if (a.len < 15) return false;
    inline for (0..15) |idx| {
        const ca = if (a[idx] >= 'A' and a[idx] <= 'Z') a[idx] + 32 else a[idx];
        const cb = comptime if (b[idx] >= 'A' and b[idx] <= 'Z') b[idx] + 32 else b[idx];
        if (ca != cb) return false;
    }
    return true;
}

inline fn closeConn(c: *Conn, ep: linux.fd_t) void {
    _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_DEL, c.fd, null);
    _ = linux.close(c.fd);
    c.fd = -1;
    c.rlen = 0;
}

fn handleData(c: *Conn, ep: linux.fd_t) void {
    while (true) {
        const avail = RBUF_SZ - 1 - c.rlen;
        if (avail == 0) break;
        const rc = linux.recvfrom(c.fd, @as([*]u8, &c.rbuf) + c.rlen, avail, 0, null, null);
        const err = linux.errno(rc);
        if (err == .SUCCESS) {
            if (rc == 0) {
                closeConn(c, ep);
                return;
            }
            c.rlen += rc;
        } else if (err == .AGAIN) {
            break;
        } else if (err == .INTR) {
            continue;
        } else {
            closeConn(c, ep);
            return;
        }
    }

    while (c.rlen > 0) {
        const hdr_end = findHeaderEnd(c.rbuf[0..c.rlen]) orelse break;

        var cl: usize = 0;
        var p: usize = 0;
        while (p < hdr_end) {
            if ((c.rbuf[p] == 'C' or c.rbuf[p] == 'c') and eqlIgnoreCase15(c.rbuf[p..hdr_end], "Content-Length:")) {
                var q = p + 15;
                while (q < hdr_end and (c.rbuf[q] == ' ' or c.rbuf[q] == '\t')) q += 1;
                while (q < hdr_end and c.rbuf[q] >= '0' and c.rbuf[q] <= '9') {
                    cl = cl * 10 + @as(usize, c.rbuf[q] - '0');
                    q += 1;
                }
                break;
            }
            // advance to next \r\n
            var nl = p;
            while (nl + 1 < hdr_end and !(c.rbuf[nl] == '\r' and c.rbuf[nl + 1] == '\n')) nl += 1;
            if (nl + 1 >= hdr_end) break;
            p = nl + 2;
        }

        const hdr_len = hdr_end + 4;
        const total_len = hdr_len + cl;
        if (c.rlen < total_len) break;

        const req_body = c.rbuf[hdr_len..total_len];
        const seq = parseU64Field(req_body, "\"seq\"");
        const val = parseU64Field(req_body, "\"val\"");

        var body: [128]u8 = undefined;
        var blen: usize = 0;
        @memcpy(body[blen .. blen + 7], "{\"seq\":");
        blen += 7;
        blen += u64ToStr(seq, @as([*]u8, &body) + blen);
        @memcpy(body[blen .. blen + 7], ",\"val\":");
        blen += 7;
        blen += u64ToStr(val *% 2, @as([*]u8, &body) + blen);
        @memcpy(body[blen .. blen + 11], ",\"ok\":true}");
        blen += 11;

        var wbuf: [WBUF_SZ]u8 = undefined;
        const resp_prefix = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: ";
        var wlen: usize = 0;
        @memcpy(wbuf[wlen .. wlen + resp_prefix.len], resp_prefix);
        wlen += resp_prefix.len;
        wlen += u64ToStr(blen, @as([*]u8, &wbuf) + wlen);
        @memcpy(wbuf[wlen .. wlen + 4], "\r\n\r\n");
        wlen += 4;
        @memcpy(wbuf[wlen .. wlen + blen], body[0..blen]);
        wlen += blen;

        var off: usize = 0;
        while (off < wlen) {
            const rc = linux.sendto(c.fd, @as([*]const u8, &wbuf) + off, wlen - off, linux.MSG.NOSIGNAL, null, 0);
            const err = linux.errno(rc);
            if (err == .SUCCESS) {
                if (rc == 0) {
                    closeConn(c, ep);
                    return;
                }
                off += rc;
            } else if (err == .AGAIN or err == .INTR) {
                continue;
            } else {
                closeConn(c, ep);
                return;
            }
        }

        const rem = c.rlen - total_len;
        if (rem > 0) {
            std.mem.copyForwards(u8, c.rbuf[0..rem], c.rbuf[total_len .. total_len + rem]);
        }
        c.rlen = rem;
    }
}

fn workerFn(arg: WorkerArg) void {
    const lfd_rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(lfd_rc) != .SUCCESS) std.process.exit(1);
    const lfd: linux.fd_t = @intCast(lfd_rc);

    var one: c_int = 1;
    const one_bytes: [*]const u8 = @ptrCast(&one);
    _ = linux.setsockopt(lfd, linux.SOL.SOCKET, linux.SO.REUSEADDR, one_bytes, @sizeOf(c_int));
    _ = linux.setsockopt(lfd, linux.SOL.SOCKET, linux.SO.REUSEPORT, one_bytes, @sizeOf(c_int));
    _ = linux.setsockopt(lfd, linux.IPPROTO.TCP, linux.TCP.NODELAY, one_bytes, @sizeOf(c_int));

    var addr = linux.sockaddr.in{
        .family = linux.AF.INET,
        .port = std.mem.nativeToBig(u16, arg.port),
        .addr = std.mem.nativeToBig(u32, 0x7f000001),
    };
    if (linux.errno(linux.bind(lfd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in))) != .SUCCESS) {
        std.process.exit(1);
    }
    if (linux.errno(linux.listen(lfd, 4096)) != .SUCCESS) {
        std.process.exit(1);
    }

    const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    if (linux.errno(ep_rc) != .SUCCESS) std.process.exit(1);
    const ep: linux.fd_t = @intCast(ep_rc);

    var lev = linux.epoll_event{
        .events = linux.EPOLL.IN | linux.EPOLL.ET,
        .data = .{ .fd = lfd },
    };
    _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_ADD, lfd, &lev);

    const pool = std.heap.page_allocator.alloc(Conn, MAX_FD) catch unreachable;
    defer std.heap.page_allocator.free(pool);
    for (pool) |*c| {
        c.fd = -1;
        c.rlen = 0;
    }

    _ = arg.ready.fetchAdd(1, .release);

    var events: [256]linux.epoll_event = undefined;
    while (!g_stop.load(.acquire)) {
        const nfds_rc = linux.epoll_wait(ep, &events, events.len, 100);
        const err = linux.errno(nfds_rc);
        if (err == .INTR) continue;
        if (err != .SUCCESS) break;

        for (events[0..nfds_rc]) |ev| {
            const fd = ev.data.fd;
            if (fd == lfd) {
                while (true) {
                    const cfd_rc = linux.accept4(lfd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC);
                    if (linux.errno(cfd_rc) != .SUCCESS) break;
                    const cfd: linux.fd_t = @intCast(cfd_rc);
                    if (cfd < 0 or @as(usize, @intCast(cfd)) >= MAX_FD) {
                        _ = linux.close(cfd);
                        continue;
                    }
                    _ = linux.setsockopt(cfd, linux.IPPROTO.TCP, linux.TCP.NODELAY, one_bytes, @sizeOf(c_int));
                    const idx: usize = @intCast(cfd);
                    pool[idx].fd = cfd;
                    pool[idx].rlen = 0;
                    var cev = linux.epoll_event{
                        .events = linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP,
                        .data = .{ .fd = cfd },
                    };
                    _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_ADD, cfd, &cev);
                }
            } else {
                const idx: usize = @intCast(fd);
                if ((ev.events & (linux.EPOLL.ERR | linux.EPOLL.HUP | linux.EPOLL.RDHUP)) != 0) {
                    closeConn(&pool[idx], ep);
                } else {
                    handleData(&pool[idx], ep);
                }
            }
        }
    }

    for (pool) |*c| {
        if (c.fd >= 0) _ = linux.close(c.fd);
    }
    _ = linux.close(ep);
    _ = linux.close(lfd);
}

pub fn main(init: std.process.Init.Minimal) void {
    var port: u16 = 18080;
    var threads: usize = 12;

    const args = init.args.vector;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = common.argSlice(args[i]);
        if (std.mem.eql(u8, a, "--port") and i + 1 < args.len) {
            i += 1;
            port = common.parseIntOr(u16, common.argSlice(args[i]), port);
        } else if (std.mem.eql(u8, a, "--threads") and i + 1 < args.len) {
            i += 1;
            threads = common.parseIntOr(usize, common.argSlice(args[i]), threads);
        }
    }
    if (threads < 1) threads = 1;
    if (threads > 64) threads = 64;

    const stop_act = linux.Sigaction{
        .handler = .{ .handler = onSig },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(.TERM, &stop_act, null);
    _ = linux.sigaction(.INT, &stop_act, null);

    const ign_act = linux.Sigaction{
        .handler = .{ .handler = linux.SIG.IGN },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(.PIPE, &ign_act, null);

    var ready = std.atomic.Value(usize).init(0);
    var handles: [64]std.Thread = undefined;
    for (0..threads) |tid| {
        handles[tid] = std.Thread.spawn(.{}, workerFn, .{WorkerArg{ .port = port, .ready = &ready }}) catch unreachable;
    }

    while (ready.load(.acquire) < threads) {
        std.atomic.spinLoopHint();
    }

    var buf: [32]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "READY {d}\n", .{port}) catch unreachable;
    common.writeStdout(msg);

    for (0..threads) |tid| {
        handles[tid].join();
    }
}
