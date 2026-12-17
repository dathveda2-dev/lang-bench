#include "common.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <signal.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <unistd.h>

/*
 * Peak C HTTP/1.1 keep-alive JSON echo server:
 * - T independent SO_REUSEPORT epoll (EPOLLET) worker threads (zero lock contention!)
 * - TCP_NODELAY + pre-allocated per-FD connection buffer pool (zero malloc per request)
 * - Fast inline HTTP/1.1 framing + JSON parser for {"seq":N,"val":V} -> {"seq":N,"val":2*V,"ok":true}
 */

#define MAX_FD 8192
#define RBUF_SZ 2048
#define WBUF_SZ 512

static volatile sig_atomic_t g_stop = 0;

static void on_sig(int s) { (void)s; g_stop = 1; }

typedef struct {
    int fd;
    int rlen;
    char rbuf[RBUF_SZ];
} srv_conn_t;

typedef struct {
    int tid;
    int port;
    pthread_barrier_t *bar;
} srv_worker_t;

static int parse_u64_field(const char *body, int blen, const char *key, uint64_t *out) {
    const char *end = body + blen;
    size_t klen = strlen(key);
    for (const char *p = body; p + klen < end; p++) {
        if (*p == '"' && memcmp(p, key, klen) == 0) {
            p += klen;
            while (p < end && (*p == ' ' || *p == ':' || *p == '\t')) p++;
            if (p >= end || *p < '0' || *p > '9') return 0;
            uint64_t v = 0;
            while (p < end && *p >= '0' && *p <= '9') {
                v = v * 10ULL + (uint64_t)(*p - '0');
                p++;
            }
            *out = v;
            return 1;
        }
    }
    return 0;
}

static inline int u64_to_str(uint64_t v, char *dst) {
    char tmp[24];
    int n = 0;
    do { tmp[n++] = (char)('0' + (v % 10ULL)); v /= 10ULL; } while (v);
    for (int i = 0; i < n; i++) dst[i] = tmp[n - 1 - i];
    return n;
}

static void handle_data(srv_conn_t *c, int ep) {
    for (;;) {
        ssize_t n = recv(c->fd, c->rbuf + c->rlen, (size_t)(RBUF_SZ - 1 - c->rlen), 0);
        if (n > 0) {
            c->rlen += (int)n;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        } else {
            epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
            close(c->fd);
            c->fd = -1;
            c->rlen = 0;
            return;
        }
    }

    /* Process complete HTTP/1.1 requests in rbuf */
    while (c->rlen > 0) {
        c->rbuf[c->rlen] = '\0';
        char *hdr_end = strstr(c->rbuf, "\r\n\r\n");
        if (!hdr_end) break;

        int cl = 0;
        const char *p = c->rbuf;
        while (p < hdr_end) {
            if ((p[0] == 'C' || p[0] == 'c') && strncasecmp(p, "Content-Length:", 15) == 0) {
                cl = atoi(p + 15);
                break;
            }
            const char *nl = strstr(p, "\r\n");
            if (!nl || nl >= hdr_end) break;
            p = nl + 2;
        }
        int hdr_len = (int)(hdr_end - c->rbuf) + 4;
        int total_len = hdr_len + cl;
        if (c->rlen < total_len) break;

        uint64_t seq = 0, val = 0;
        parse_u64_field(c->rbuf + hdr_len, cl, "\"seq\"", &seq);
        parse_u64_field(c->rbuf + hdr_len, cl, "\"val\"", &val);

        char body[128];
        int blen = 0;
        memcpy(body + blen, "{\"seq\":", 7); blen += 7;
        blen += u64_to_str(seq, body + blen);
        memcpy(body + blen, ",\"val\":", 7); blen += 7;
        blen += u64_to_str(val * 2ULL, body + blen);
        memcpy(body + blen, ",\"ok\":true}", 11); blen += 11;

        char wbuf[WBUF_SZ];
        int wlen = 0;
        memcpy(wbuf + wlen,
               "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: ", 89);
        wlen += 89;
        wlen += u64_to_str((uint64_t)blen, wbuf + wlen);
        memcpy(wbuf + wlen, "\r\n\r\n", 4); wlen += 4;
        memcpy(wbuf + wlen, body, (size_t)blen); wlen += blen;

        int off = 0;
        while (off < wlen) {
            ssize_t s = send(c->fd, wbuf + off, (size_t)(wlen - off), MSG_NOSIGNAL);
            if (s > 0) off += (int)s;
            else if (s < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) continue;
            else {
                epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                close(c->fd);
                c->fd = -1;
                c->rlen = 0;
                return;
            }
        }

        int rem = c->rlen - total_len;
        if (rem > 0) memmove(c->rbuf, c->rbuf + total_len, (size_t)rem);
        c->rlen = rem;
    }
}

static void *worker_fn(void *arg) {
    srv_worker_t *w = (srv_worker_t *)arg;
    int lfd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    int one = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(lfd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
    setsockopt(lfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)w->port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(lfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("bind");
        exit(1);
    }
    if (listen(lfd, 4096) < 0) {
        perror("listen");
        exit(1);
    }

    int ep = epoll_create1(EPOLL_CLOEXEC);
    struct epoll_event ev = { .events = EPOLLIN | EPOLLET, .data.fd = lfd };
    epoll_ctl(ep, EPOLL_CTL_ADD, lfd, &ev);

    srv_conn_t *pool = calloc(MAX_FD, sizeof(srv_conn_t));
    for (int i = 0; i < MAX_FD; i++) pool[i].fd = -1;

    pthread_barrier_wait(w->bar);

    struct epoll_event events[256];
    while (!g_stop) {
        int nfds = epoll_wait(ep, events, 256, 100);
        if (nfds < 0) {
            if (errno == EINTR) continue;
            break;
        }
        for (int i = 0; i < nfds; i++) {
            int fd = events[i].data.fd;
            if (fd == lfd) {
                for (;;) {
                    int cfd = accept4(lfd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
                    if (cfd < 0) break;
                    if (cfd >= MAX_FD) { close(cfd); continue; }
                    setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
                    pool[cfd].fd = cfd;
                    pool[cfd].rlen = 0;
                    struct epoll_event cev = { .events = EPOLLIN | EPOLLET | EPOLLRDHUP, .data.fd = cfd };
                    epoll_ctl(ep, EPOLL_CTL_ADD, cfd, &cev);
                }
            } else {
                if (events[i].events & (EPOLLERR | EPOLLHUP | EPOLLRDHUP)) {
                    epoll_ctl(ep, EPOLL_CTL_DEL, fd, NULL);
                    close(fd);
                    pool[fd].fd = -1;
                    pool[fd].rlen = 0;
                } else {
                    handle_data(&pool[fd], ep);
                }
            }
        }
    }

    for (int i = 0; i < MAX_FD; i++) if (pool[i].fd >= 0) close(pool[i].fd);
    free(pool);
    close(ep);
    close(lfd);
    return NULL;
}

int main(int argc, char **argv) {
    int port = 18080, threads = 12;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) port = atoi(argv[++i]);
        else if (strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = atoi(argv[++i]);
    }
    signal(SIGTERM, on_sig);
    signal(SIGINT, on_sig);
    signal(SIGPIPE, SIG_IGN);

    pthread_barrier_t bar;
    pthread_barrier_init(&bar, NULL, (unsigned)(threads + 1));

    srv_worker_t *ws = calloc((size_t)threads, sizeof(srv_worker_t));
    pthread_t *pths = calloc((size_t)threads, sizeof(pthread_t));
    for (int i = 0; i < threads; i++) {
        ws[i].tid = i;
        ws[i].port = port;
        ws[i].bar = &bar;
        pthread_create(&pths[i], NULL, worker_fn, &ws[i]);
    }

    pthread_barrier_wait(&bar);
    printf("READY %d\n", port);
    fflush(stdout);

    for (int i = 0; i < threads; i++) pthread_join(pths[i], NULL);
    pthread_barrier_destroy(&bar);
    free(ws); free(pths);
    return 0;
}
