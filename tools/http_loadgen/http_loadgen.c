#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

/*
 * High-performance multi-threaded epoll HTTP/1.1 keep-alive load generator.
 * - Maintains C persistent keep-alive connections across T worker threads.
 * - Sends POST /echo with JSON {"seq":<seq>,"msg":"benchmark-payload","val":<val>}
 * - Strictly parses HTTP 200 status, Content-Length, and validates JSON val == 2*sent_val.
 * - Records microsecond latency histogram (0..999,999 us + overflow) per thread lock-free.
 */

#define HIST_MAX_US 200000
#define READ_BUF_SIZE 4096
#define WRITE_BUF_SIZE 512

static inline uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

typedef enum {
    ST_CONNECTING = 0,
    ST_WRITING,
    ST_READING
} conn_state_t;

typedef struct {
    int fd;
    conn_state_t state;
    uint64_t seq;
    uint64_t val;
    uint64_t req_start_ns;
    char wbuf[WRITE_BUF_SIZE];
    int wlen;
    int woff;
    char rbuf[READ_BUF_SIZE];
    int rlen;
} conn_t;

typedef struct {
    int tid;
    const char *host;
    int port;
    int num_conns;
    uint64_t warmup_end_ns;
    uint64_t bench_end_ns;
    uint64_t requests;
    uint64_t errors;
    uint64_t checksum_mismatch;
    uint64_t *hist;
    uint64_t hist_overflow;
} worker_t;

static int set_nonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0) return -1;
    return fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

static void prepare_request(conn_t *c, uint64_t seq_base) {
    c->seq = seq_base;
    c->val = (seq_base % 1000000ULL) + 1ULL;
    char body[128];
    int blen = snprintf(body, sizeof(body),
                        "{\"seq\":%llu,\"msg\":\"benchmark-payload\",\"val\":%llu}",
                        (unsigned long long)c->seq, (unsigned long long)c->val);
    c->wlen = snprintf(c->wbuf, sizeof(c->wbuf),
                       "POST /echo HTTP/1.1\r\n"
                       "Host: 127.0.0.1\r\n"
                       "Content-Type: application/json\r\n"
                       "Connection: keep-alive\r\n"
                       "Content-Length: %d\r\n\r\n%s",
                       blen, body);
    c->woff = 0;
    c->rlen = 0;
    c->state = ST_WRITING;
    c->req_start_ns = now_ns();
}

static int parse_int_after(const char *s, const char *key, uint64_t *out) {
    const char *p = strstr(s, key);
    if (!p) return 0;
    p += strlen(key);
    while (*p == ' ' || *p == ':' || *p == '\t') p++;
    if (*p < '0' || *p > '9') return 0;
    uint64_t v = 0;
    while (*p >= '0' && *p <= '9') {
        v = v * 10ULL + (uint64_t)(*p - '0');
        p++;
    }
    *out = v;
    return 1;
}

/* Returns: 0 = incomplete, 1 = complete & valid, -1 = protocol/validation error */
static int check_response(conn_t *c, int *consumed_out) {
    if (c->rlen < 16) return 0;
    c->rbuf[c->rlen] = '\0';
    char *hdr_end = strstr(c->rbuf, "\r\n\r\n");
    if (!hdr_end) return 0;

    if (strncmp(c->rbuf, "HTTP/1.1 200", 12) != 0 &&
        strncmp(c->rbuf, "HTTP/1.0 200", 12) != 0) {
        return -1;
    }

    int cl = -1;
    const char *p = c->rbuf;
    while (p < hdr_end) {
        if (strncasecmp(p, "Content-Length:", 15) == 0) {
            cl = atoi(p + 15);
            break;
        }
        const char *nl = strstr(p, "\r\n");
        if (!nl || nl >= hdr_end) break;
        p = nl + 2;
    }
    if (cl < 0) return -1;

    int hdr_len = (int)(hdr_end - c->rbuf) + 4;
    int total_len = hdr_len + cl;
    if (c->rlen < total_len) return 0;

    /* Validate JSON body */
    char saved = c->rbuf[total_len];
    c->rbuf[total_len] = '\0';
    const char *body = c->rbuf + hdr_len;
    uint64_t rseq = 0, rval = 0;
    int ok = parse_int_after(body, "\"seq\"", &rseq) &&
             parse_int_after(body, "\"val\"", &rval) &&
             strstr(body, "true") != NULL &&
             rseq == c->seq &&
             rval == c->val * 2ULL;
    c->rbuf[total_len] = saved;
    *consumed_out = total_len;
    return ok ? 1 : -1;
}

static int open_conn(const char *host, int port) {
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    inet_pton(AF_INET, host, &addr.sin_addr);
    int rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (rc < 0 && errno != EINPROGRESS) {
        close(fd);
        return -1;
    }
    return fd;
}

static void *worker_main(void *arg) {
    worker_t *w = (worker_t *)arg;
    int ep = epoll_create1(EPOLL_CLOEXEC);
    if (ep < 0) {
        w->errors++;
        return NULL;
    }

    conn_t *conns = calloc((size_t)w->num_conns, sizeof(conn_t));
    uint64_t seq_counter = ((uint64_t)w->tid + 1ULL) * 1000000000ULL;

    for (int i = 0; i < w->num_conns; i++) {
        conns[i].fd = open_conn(w->host, w->port);
        if (conns[i].fd < 0) {
            w->errors++;
            continue;
        }
        conns[i].state = ST_CONNECTING;
        struct epoll_event ev;
        ev.events = EPOLLOUT | EPOLLERR | EPOLLHUP;
        ev.data.ptr = &conns[i];
        epoll_ctl(ep, EPOLL_CTL_ADD, conns[i].fd, &ev);
    }

    struct epoll_event events[256];
    for (;;) {
        uint64_t t = now_ns();
        if (t >= w->bench_end_ns) break;

        int nfds = epoll_wait(ep, events, 256, 50);
        if (nfds < 0) {
            if (errno == EINTR) continue;
            break;
        }
        t = now_ns();

        for (int i = 0; i < nfds; i++) {
            conn_t *c = (conn_t *)events[i].data.ptr;
            uint32_t evf = events[i].events;

            if (evf & (EPOLLERR | EPOLLHUP)) {
                w->errors++;
                epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                close(c->fd);
                c->fd = open_conn(w->host, w->port);
                if (c->fd >= 0) {
                    c->state = ST_CONNECTING;
                    struct epoll_event nev = { .events = EPOLLOUT | EPOLLERR | EPOLLHUP, .data.ptr = c };
                    epoll_ctl(ep, EPOLL_CTL_ADD, c->fd, &nev);
                }
                continue;
            }

            if (c->state == ST_CONNECTING && (evf & EPOLLOUT)) {
                int so_err = 0;
                socklen_t slen = sizeof(so_err);
                getsockopt(c->fd, SOL_SOCKET, SO_ERROR, &so_err, &slen);
                if (so_err != 0) {
                    w->errors++;
                    epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                    close(c->fd);
                    c->fd = -1;
                    continue;
                }
                prepare_request(c, ++seq_counter);
            }

            if (c->state == ST_WRITING && (evf & EPOLLOUT)) {
                while (c->woff < c->wlen) {
                    ssize_t n = send(c->fd, c->wbuf + c->woff, (size_t)(c->wlen - c->woff), MSG_NOSIGNAL);
                    if (n > 0) {
                        c->woff += (int)n;
                    } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                        break;
                    } else {
                        w->errors++;
                        epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                        close(c->fd);
                        c->fd = -1;
                        break;
                    }
                }
                if (c->fd >= 0 && c->woff == c->wlen) {
                    c->state = ST_READING;
                    struct epoll_event nev = { .events = EPOLLIN | EPOLLERR | EPOLLHUP, .data.ptr = c };
                    epoll_ctl(ep, EPOLL_CTL_MOD, c->fd, &nev);
                }
            }

            if (c->fd >= 0 && c->state == ST_READING && (evf & EPOLLIN)) {
                for (;;) {
                    int space = READ_BUF_SIZE - 1 - c->rlen;
                    if (space <= 0) {
                        w->errors++;
                        epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                        close(c->fd);
                        c->fd = -1;
                        break;
                    }
                    ssize_t n = recv(c->fd, c->rbuf + c->rlen, (size_t)space, 0);
                    if (n > 0) {
                        c->rlen += (int)n;
                    } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                        break;
                    } else {
                        /* Connection closed by peer */
                        w->errors++;
                        epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                        close(c->fd);
                        c->fd = open_conn(w->host, w->port);
                        if (c->fd >= 0) {
                            c->state = ST_CONNECTING;
                            struct epoll_event nev = { .events = EPOLLOUT | EPOLLERR | EPOLLHUP, .data.ptr = c };
                            epoll_ctl(ep, EPOLL_CTL_ADD, c->fd, &nev);
                        }
                        break;
                    }
                }
                if (c->fd >= 0 && c->state == ST_READING) {
                    int consumed = 0;
                    int res = check_response(c, &consumed);
                    if (res == 1) {
                        uint64_t done_ns = now_ns();
                        if (done_ns >= w->warmup_end_ns && done_ns < w->bench_end_ns) {
                            uint64_t lat_us = (done_ns - c->req_start_ns) / 1000ULL;
                            w->requests++;
                            if (lat_us < HIST_MAX_US) w->hist[lat_us]++;
                            else w->hist_overflow++;
                        }
                        prepare_request(c, ++seq_counter);
                        /* Try immediate write to save an epoll_wait round-trip */
                        ssize_t n = send(c->fd, c->wbuf, (size_t)c->wlen, MSG_NOSIGNAL);
                        if (n == c->wlen) {
                            c->woff = c->wlen;
                            c->state = ST_READING;
                        } else if (n > 0) {
                            c->woff = (int)n;
                            struct epoll_event nev = { .events = EPOLLOUT | EPOLLERR | EPOLLHUP, .data.ptr = c };
                            epoll_ctl(ep, EPOLL_CTL_MOD, c->fd, &nev);
                        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                            struct epoll_event nev = { .events = EPOLLOUT | EPOLLERR | EPOLLHUP, .data.ptr = c };
                            epoll_ctl(ep, EPOLL_CTL_MOD, c->fd, &nev);
                        } else {
                            w->errors++;
                            epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                            close(c->fd);
                            c->fd = -1;
                        }
                    } else if (res < 0) {
                        w->checksum_mismatch++;
                        w->errors++;
                        epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
                        close(c->fd);
                        c->fd = -1;
                    }
                }
            }
        }
    }

    for (int i = 0; i < w->num_conns; i++) {
        if (conns[i].fd >= 0) close(conns[i].fd);
    }
    free(conns);
    close(ep);
    return NULL;
}

static uint64_t percentile_us(const uint64_t *hist, uint64_t overflow, uint64_t total, double pct) {
    if (total == 0) return 0;
    uint64_t target = (uint64_t)((double)total * pct);
    if (target == 0) target = 1;
    uint64_t acc = 0;
    for (uint64_t i = 0; i < HIST_MAX_US; i++) {
        acc += hist[i];
        if (acc >= target) return i;
    }
    (void)overflow;
    return HIST_MAX_US;
}

int main(int argc, char **argv) {
    const char *host = "127.0.0.1";
    int port = 18080;
    int conns = 512;
    int threads = 4;
    int warmup_s = 3;
    int duration_s = 10;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--host") == 0 && i + 1 < argc) host = argv[++i];
        else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) port = atoi(argv[++i]);
        else if (strcmp(argv[i], "--conns") == 0 && i + 1 < argc) conns = atoi(argv[++i]);
        else if (strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = atoi(argv[++i]);
        else if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup_s = atoi(argv[++i]);
        else if (strcmp(argv[i], "--duration") == 0 && i + 1 < argc) duration_s = atoi(argv[++i]);
    }

    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl) == 0) {
        rl.rlim_cur = rl.rlim_max;
        setrlimit(RLIMIT_NOFILE, &rl);
    }

    if (threads < 1) threads = 1;
    if (conns < threads) threads = conns;

    uint64_t start_ns = now_ns();
    uint64_t warmup_end_ns = start_ns + (uint64_t)warmup_s * 1000000000ULL;
    uint64_t bench_end_ns = warmup_end_ns + (uint64_t)duration_s * 1000000000ULL;

    worker_t *workers = calloc((size_t)threads, sizeof(worker_t));
    pthread_t *pths = calloc((size_t)threads, sizeof(pthread_t));
    int base_c = conns / threads;
    int rem_c = conns % threads;

    for (int i = 0; i < threads; i++) {
        workers[i].tid = i;
        workers[i].host = host;
        workers[i].port = port;
        workers[i].num_conns = base_c + (i < rem_c ? 1 : 0);
        workers[i].warmup_end_ns = warmup_end_ns;
        workers[i].bench_end_ns = bench_end_ns;
        workers[i].hist = calloc(HIST_MAX_US, sizeof(uint64_t));
        pthread_create(&pths[i], NULL, worker_main, &workers[i]);
    }

    uint64_t total_req = 0, total_err = 0, total_mismatch = 0, total_ovf = 0;
    uint64_t *merged = calloc(HIST_MAX_US, sizeof(uint64_t));
    for (int i = 0; i < threads; i++) {
        pthread_join(pths[i], NULL);
        total_req += workers[i].requests;
        total_err += workers[i].errors;
        total_mismatch += workers[i].checksum_mismatch;
        total_ovf += workers[i].hist_overflow;
        for (size_t b = 0; b < HIST_MAX_US; b++) merged[b] += workers[i].hist[b];
        free(workers[i].hist);
    }

    double rps = duration_s > 0 ? (double)total_req / (double)duration_s : 0.0;
    uint64_t p50 = percentile_us(merged, total_ovf, total_req, 0.50);
    uint64_t p95 = percentile_us(merged, total_ovf, total_req, 0.95);
    uint64_t p99 = percentile_us(merged, total_ovf, total_req, 0.99);
    uint64_t p999 = percentile_us(merged, total_ovf, total_req, 0.999);

    printf("{\"rps\":%.2f,\"total_requests\":%llu,\"errors\":%llu,\"checksum_mismatch\":%llu,"
           "\"p50_us\":%llu,\"p95_us\":%llu,\"p99_us\":%llu,\"p999_us\":%llu,\"conns\":%d,\"duration_s\":%d}\n",
           rps,
           (unsigned long long)total_req,
           (unsigned long long)total_err,
           (unsigned long long)total_mismatch,
           (unsigned long long)p50,
           (unsigned long long)p95,
           (unsigned long long)p99,
           (unsigned long long)p999,
           conns, duration_s);

    free(merged);
    free(workers);
    free(pths);
    return (total_err == 0 && total_mismatch == 0 && total_req > 0) ? 0 : 1;
}
