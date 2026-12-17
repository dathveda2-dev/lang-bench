#include "common.hpp"
#include <arpa/inet.h>
#include <atomic>
#include <barrier>
#include <cerrno>
#include <charconv>
#include <csignal>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>

namespace {
constexpr int MAX_FD = 8192;
constexpr int RBUF_SZ = 2048;
std::atomic<bool> g_stop{false};

void on_sig(int) noexcept { g_stop.store(true, std::memory_order_relaxed); }

struct Conn {
    int fd = -1;
    int rlen = 0;
    char rbuf[RBUF_SZ];
};

bool parse_u64_field(std::string_view body, std::string_view key, uint64_t &out) noexcept {
    size_t pos = body.find(key);
    if (pos == std::string_view::npos) return false;
    pos += key.size();
    while (pos < body.size() && (body[pos] == ' ' || body[pos] == ':' || body[pos] == '\t')) ++pos;
    auto res = std::from_chars(body.data() + pos, body.data() + body.size(), out);
    return res.ec == std::errc{};
}

void handle_data(Conn &c, int ep) noexcept {
    for (;;) {
        ssize_t n = recv(c.fd, c.rbuf + c.rlen, static_cast<size_t>(RBUF_SZ - 1 - c.rlen), 0);
        if (n > 0) c.rlen += static_cast<int>(n);
        else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        else {
            epoll_ctl(ep, EPOLL_CTL_DEL, c.fd, nullptr);
            close(c.fd); c.fd = -1; c.rlen = 0;
            return;
        }
    }
    while (c.rlen > 0) {
        std::string_view sv(c.rbuf, static_cast<size_t>(c.rlen));
        size_t hdr_end = sv.find("\r\n\r\n");
        if (hdr_end == std::string_view::npos) break;
        int cl = 0;
        size_t pos = 0;
        while (pos < hdr_end) {
            if (hdr_end - pos > 15 && strncasecmp(sv.data() + pos, "Content-Length:", 15) == 0) {
                cl = std::atoi(sv.data() + pos + 15);
                break;
            }
            size_t nl = sv.find("\r\n", pos);
            if (nl == std::string_view::npos || nl >= hdr_end) break;
            pos = nl + 2;
        }
        int hdr_len = static_cast<int>(hdr_end) + 4;
        int total_len = hdr_len + cl;
        if (c.rlen < total_len) break;

        uint64_t seq = 0, val = 0;
        std::string_view body(c.rbuf + hdr_len, static_cast<size_t>(cl));
        parse_u64_field(body, "\"seq\"", seq);
        parse_u64_field(body, "\"val\"", val);

        char jbuf[128];
        char *jp = jbuf;
        std::memcpy(jp, "{\"seq\":", 7); jp += 7;
        jp = std::to_chars(jp, jbuf + sizeof(jbuf), seq).ptr;
        std::memcpy(jp, ",\"val\":", 7); jp += 7;
        jp = std::to_chars(jp, jbuf + sizeof(jbuf), val * 2ULL).ptr;
        std::memcpy(jp, ",\"ok\":true}", 11); jp += 11;
        int blen = static_cast<int>(jp - jbuf);

        char wbuf[512];
        char *wp = wbuf;
        constexpr std::string_view hdr =
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: ";
        std::memcpy(wp, hdr.data(), hdr.size()); wp += hdr.size();
        wp = std::to_chars(wp, wbuf + sizeof(wbuf), blen).ptr;
        std::memcpy(wp, "\r\n\r\n", 4); wp += 4;
        std::memcpy(wp, jbuf, static_cast<size_t>(blen)); wp += blen;
        int wlen = static_cast<int>(wp - wbuf);

        int off = 0;
        while (off < wlen) {
            ssize_t s = send(c.fd, wbuf + off, static_cast<size_t>(wlen - off), MSG_NOSIGNAL);
            if (s > 0) off += static_cast<int>(s);
            else if (s < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) continue;
            else {
                epoll_ctl(ep, EPOLL_CTL_DEL, c.fd, nullptr);
                close(c.fd); c.fd = -1; c.rlen = 0;
                return;
            }
        }
        int rem = c.rlen - total_len;
        if (rem > 0) std::memmove(c.rbuf, c.rbuf + total_len, static_cast<size_t>(rem));
        c.rlen = rem;
    }
}
} // namespace

int main(int argc, char **argv) {
    int port = 18080, threads = 12;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--port") == 0 && i + 1 < argc) port = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = std::atoi(argv[++i]);
    }
    std::signal(SIGTERM, on_sig);
    std::signal(SIGINT, on_sig);
    std::signal(SIGPIPE, SIG_IGN);

    std::barrier bar(threads + 1);
    std::vector<std::jthread> workers;
    workers.reserve(static_cast<size_t>(threads));
    for (int t = 0; t < threads; ++t) {
        workers.emplace_back([port, &bar]() {
            int lfd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
            int one = 1;
            setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
            setsockopt(lfd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
            setsockopt(lfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
            sockaddr_in addr{};
            addr.sin_family = AF_INET;
            addr.sin_port = htons(static_cast<uint16_t>(port));
            addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            if (bind(lfd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) < 0) std::exit(1);
            if (listen(lfd, 4096) < 0) std::exit(1);

            int ep = epoll_create1(EPOLL_CLOEXEC);
            epoll_event ev{}; ev.events = EPOLLIN | EPOLLET; ev.data.fd = lfd;
            epoll_ctl(ep, EPOLL_CTL_ADD, lfd, &ev);

            std::vector<Conn> pool(MAX_FD);
            bar.arrive_and_wait();

            epoll_event events[256];
            while (!g_stop.load(std::memory_order_relaxed)) {
                int nfds = epoll_wait(ep, events, 256, 100);
                if (nfds < 0) { if (errno == EINTR) continue; break; }
                for (int i = 0; i < nfds; ++i) {
                    int fd = events[i].data.fd;
                    if (fd == lfd) {
                        for (;;) {
                            int cfd = accept4(lfd, nullptr, nullptr, SOCK_NONBLOCK | SOCK_CLOEXEC);
                            if (cfd < 0) break;
                            if (cfd >= MAX_FD) { close(cfd); continue; }
                            setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
                            pool[cfd].fd = cfd; pool[cfd].rlen = 0;
                            epoll_event cev{}; cev.events = EPOLLIN | EPOLLET | EPOLLRDHUP; cev.data.fd = cfd;
                            epoll_ctl(ep, EPOLL_CTL_ADD, cfd, &cev);
                        }
                    } else if (events[i].events & (EPOLLERR | EPOLLHUP | EPOLLRDHUP)) {
                        epoll_ctl(ep, EPOLL_CTL_DEL, fd, nullptr);
                        close(fd); pool[fd].fd = -1; pool[fd].rlen = 0;
                    } else {
                        handle_data(pool[fd], ep);
                    }
                }
            }
            for (auto &c : pool) if (c.fd >= 0) close(c.fd);
            close(ep); close(lfd);
        });
    }

    bar.arrive_and_wait();
    std::printf("READY %d\n", port);
    std::fflush(stdout);
    return 0;
}
