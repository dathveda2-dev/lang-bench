const std = @import("std");
const linux = std.os.linux;
const common = @import("common.zig");

/// Unchained http-echo:
/// Bare-metal Zig 0.17.1 + raw Linux SO_REUSEPORT epoll (EPOLLET) + TCP_NODELAY + TCP_QUICKACK
/// + SO_BUSY_POLL + AVX2 inline ASM header terminator scan + zero-alloc pre-headed response template.

const MAX_FD: usize = 8192;
const RBUF_SZ: usize = 2048;
const WBUF_SZ: usize = 256;
const TCP_QUICKACK: u32 = 12;
const SO_BUSY_POLL: u32 = 46;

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

/// AVX2 inline ASM scan for '\r' to find "\r\n\r\n" header terminator rapidly.
inline fn findHdrEndAsm(buf: []const u8) ?usize {
    if (buf.len < 4) return null;
    var pos: usize = 0;
    const ptr = buf.ptr;
    while (pos + 32 <= buf.len) {
        var mask: u32 = undefined;
        asm volatile (
            \\vmovd %[ch], %%xmm0
            \\vpbroadcastb %%xmm0, %%ymm0
            \\vpcmpeqb (%[p]), %%ymm0, %%ymm1
            \\vpmovmskb %%ymm1, %[m]
            : [m] "=r" (mask),
            : [p] "r" (ptr + pos),
              [ch] "r" (@as(u32, '\r')),
            : .{ .ymm0 = true, .ymm1 = true }
        );
        while (mask != 0) {
            const bit: usize = @ctz(mask);
            mask &= mask - 1;
            const i = pos + bit;
            if (i + 3 < buf.len and ptr[i + 1] == '\n' and ptr[i + 2] == '\r' and ptr[i + 3] == '\n') {
                return i;
            }
        }
        pos += 32;
    }
    while (pos + 3 < buf.len) : (pos += 1) {
        if (ptr[pos] == '\r' and ptr[pos + 1] == '\n' and ptr[pos + 2] == '\r' and ptr[pos + 3] == '\n') {
            return pos;
        }
    }
    return null;
}

inline fn parseU64Field(body: []const u8, comptime key: []const u8) u64 {
    const pos_opt = std.mem.indexOf(u8, body, key);
    if (pos_opt == null) return 0;
    var p = pos_opt.? + key.len;
    while (p < body.len and (body[p] == ' ' or body[p] == ':' or body[p] == '\t')) p += 1;
    var v: u64 = 0;
    while (p < body.len and body[p] >= '0' and body[p] <= '9') : (p += 1) {
        v = v * 10 + @as(u64, body[p] - '0');
    }
    return v;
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

const RESP_PREFIX = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: ";

fn handleData(c: *Conn, ep: linux.fd_t) void {
    while (true) {
        const space = RBUF_SZ - c.rlen;
        if (space == 0) break;
        const rc = linux.recvfrom(c.fd, c.rbuf[c.rlen..].ptr, space, 0, null, null);
        const err = linux.errno(rc);
        if (err == .SUCCESS) {
            if (rc == 0) {
                _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_DEL, c.fd, null);
                _ = linux.close(c.fd);
                c.fd = -1;
                c.rlen = 0;
                return;
            }
            c.rlen += rc;
        } else if (err == .AGAIN) {
            break;
        } else {
            _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_DEL, c.fd, null);
            _ = linux.close(c.fd);
            c.fd = -1;
            c.rlen = 0;
            return;
        }
    }

    var wbuf: [WBUF_SZ]u8 = undefined;
    @memcpy(wbuf[0..RESP_PREFIX.len], RESP_PREFIX);

    while (c.rlen > 0) {
        const sv = c.rbuf[0..c.rlen];
        const he = findHdrEndAsm(sv) orelse break;

        // Fast Content-Length parse
        var cl: usize = 0;
        if (std.mem.indexOf(u8, sv[0..he], "Content-Length:")) |ci| {
            var p = ci + 15;
            while (p < he and sv[p] == ' ') p += 1;
            while (p < he and sv[p] >= '0' and sv[p] <= '9') : (p += 1) {
                cl = cl * 10 + @as(usize, sv[p] - '0');
            }
        } else if (std.mem.indexOf(u8, sv[0..he], "content-length:")) |ci| {
            var p = ci + 15;
            while (p < he and sv[p] == ' ') p += 1;
            while (p < he and sv[p] >= '0' and sv[p] <= '9') : (p += 1) {
                cl = cl * 10 + @as(usize, sv[p] - '0');
            }
        }

        const hdr_len = he + 4;
        const total_len = hdr_len + cl;
        if (c.rlen < total_len) break;

        const body = sv[hdr_len..total_len];
        const seq = parseU64Field(body, "\"seq\"");
        const val = parseU64Field(body, "\"val\"");

        var jbuf: [96]u8 = undefined;
        var jlen: usize = 0;
        @memcpy(jbuf[0..7], "{\"seq\":"); jlen = 7;
        jlen += u64ToStr(seq, jbuf[jlen..].ptr);
        @memcpy(jbuf[jlen .. jlen + 7], ",\"val\":"); jlen += 7;
        jlen += u64ToStr(val *% 2, jbuf[jlen..].ptr);
        @memcpy(jbuf[jlen .. jlen + 11], ",\"ok\":true}"); jlen += 11;

        var wlen: usize = RESP_PREFIX.len;
        wlen += u64ToStr(jlen, wbuf[wlen..].ptr);
        @memcpy(wbuf[wlen .. wlen + 4], "\r\n\r\n"); wlen += 4;
        @memcpy(wbuf[wlen .. wlen + jlen], jbuf[0..jlen]); wlen += jlen;

        var off: usize = 0;
        while (off < wlen) {
            const rc = linux.sendto(c.fd, wbuf[off..].ptr, wlen - off, linux.MSG.NOSIGNAL, null, 0);
            const err = linux.errno(rc);
            if (err == .SUCCESS) {
                off += rc;
            } else if (err == .AGAIN) {
                continue;
            } else {
                _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_DEL, c.fd, null);
                _ = linux.close(c.fd);
                c.fd = -1;
                c.rlen = 0;
                return;
            }
        }

        const rem = c.rlen - total_len;
        if (rem > 0) std.mem.copyForwards(u8, c.rbuf[0..rem], c.rbuf[total_len..c.rlen]);
        c.rlen = rem;
    }
}

fn workerMain(arg: WorkerArg) void {
    const lfd_rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0);
    const lfd: linux.fd_t = @intCast(lfd_rc);
    const one: i32 = 1;
    const busy_us: i32 = 50;
    _ = linux.setsockopt(lfd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(i32));
    _ = linux.setsockopt(lfd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(i32));
    _ = linux.setsockopt(lfd, linux.SOL.SOCKET, SO_BUSY_POLL, std.mem.asBytes(&busy_us), @sizeOf(i32));
    _ = linux.setsockopt(lfd, linux.IPPROTO.TCP, linux.TCP.NODELAY, std.mem.asBytes(&one), @sizeOf(i32));

    var addr: linux.sockaddr.in = .{
        .family = linux.AF.INET,
        .port = std.mem.nativeToBig(u16, arg.port),
        .addr = std.mem.nativeToBig(u32, 0x7F000001),
    };
    _ = linux.bind(lfd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in));
    _ = linux.listen(lfd, 4096);

    const ep: linux.fd_t = @intCast(linux.epoll_create1(linux.EPOLL.CLOEXEC));
    var ev: linux.epoll_event = .{
        .events = linux.EPOLL.IN | linux.EPOLL.ET,
        .data = .{ .fd = lfd },
    };
    _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_ADD, lfd, &ev);

    const pool = std.heap.page_allocator.alloc(Conn, MAX_FD) catch unreachable;
    defer std.heap.page_allocator.free(pool);
    for (pool) |*c| { c.fd = -1; c.rlen = 0; }

    _ = arg.ready.fetchAdd(1, .acq_rel);

    var events: [256]linux.epoll_event = undefined;
    while (!g_stop.load(.acquire)) {
        const nfds_rc = linux.epoll_wait(ep, &events, 256, 100);
        const err = linux.errno(nfds_rc);
        if (err == .INTR) continue;
        if (err != .SUCCESS) break;
        const nfds: usize = nfds_rc;
        for (0..nfds) |i| {
            const fd = events[i].data.fd;
            const ef = events[i].events;
            if (fd == lfd) {
                while (true) {
                    const cfd_rc = linux.accept4(lfd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC);
                    if (linux.errno(cfd_rc) != .SUCCESS) break;
                    const cfd: linux.fd_t = @intCast(cfd_rc);
                    if (cfd < 0 or @as(usize, @intCast(cfd)) >= MAX_FD) {
                        _ = linux.close(cfd);
                        continue;
                    }
                    _ = linux.setsockopt(cfd, linux.IPPROTO.TCP, linux.TCP.NODELAY, std.mem.asBytes(&one), @sizeOf(i32));
                    _ = linux.setsockopt(cfd, linux.IPPROTO.TCP, TCP_QUICKACK, std.mem.asBytes(&one), @sizeOf(i32));
                    _ = linux.setsockopt(cfd, linux.SOL.SOCKET, SO_BUSY_POLL, std.mem.asBytes(&busy_us), @sizeOf(i32));
                    const ufd: usize = @intCast(cfd);
                    pool[ufd].fd = cfd;
                    pool[ufd].rlen = 0;
                    var cev: linux.epoll_event = .{
                        .events = linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP,
                        .data = .{ .fd = cfd },
                    };
                    _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_ADD, cfd, &cev);
                }
            } else if ((ef & (linux.EPOLL.ERR | linux.EPOLL.HUP | linux.EPOLL.RDHUP)) != 0) {
                _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_DEL, fd, null);
                _ = linux.close(fd);
                const ufd: usize = @intCast(fd);
                pool[ufd].fd = -1;
                pool[ufd].rlen = 0;
            } else {
                handleData(&pool[@intCast(fd)], ep);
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
    var idx: usize = 1;
    while (idx < args.len) : (idx += 1) {
        const a = common.argSlice(args[idx]);
        if (std.mem.eql(u8, a, "--port") and idx + 1 < args.len) {
            idx += 1; port = common.parseIntOr(u16, common.argSlice(args[idx]), 18080);
        } else if (std.mem.eql(u8, a, "--threads") and idx + 1 < args.len) {
            idx += 1; threads = common.parseIntOr(usize, common.argSlice(args[idx]), 12);
        }
    }
    if (threads > 32) threads = 32;
    if (threads < 1) threads = 1;

    var sa = linux.Sigaction{
        .handler = .{ .handler = onSig },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(.TERM, &sa, null);
    _ = linux.sigaction(.INT, &sa, null);
    var sa_ign = linux.Sigaction{
        .handler = .{ .handler = linux.SIG.IGN },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };
    _ = linux.sigaction(.PIPE, &sa_ign, null);

    var ready = std.atomic.Value(usize).init(0);
    var handles: [32]std.Thread = undefined;
    for (0..threads) |t| {
        handles[t] = std.Thread.spawn(.{}, workerMain, .{WorkerArg{ .port = port, .ready = &ready }}) catch unreachable;
    }
    while (ready.load(.acquire) < threads) std.atomic.spinLoopHint();

    var rbuf: [32]u8 = undefined;
    const rmsg = std.fmt.bufPrint(&rbuf, "READY {d}\n", .{port}) catch unreachable;
    common.writeStdout(rmsg);

    for (0..threads) |t| handles[t].join();
}
