#ifndef LANG_BENCH_COMMON_H
#define LANG_BENCH_COMMON_H

#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static inline uint64_t bench_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static inline uint32_t splitmix32(uint32_t *state) {
    uint32_t s = (*state += 0x9e3779b9u);
    uint32_t z = s;
    z = (z ^ (z >> 16)) * 0x85ebca6bu;
    z = (z ^ (z >> 13)) * 0xc2b2ae35u;
    return z ^ (z >> 16);
}

static inline void bench_print_timings(const char *checksum,
                                       const uint64_t *warmup_ns, int warmup,
                                       const uint64_t *iter_ns, int iters) {
    printf("CHECKSUM=%s\n", checksum);
    printf("WARMUP_NS=");
    for (int i = 0; i < warmup; i++) {
        if (i) putchar(',');
        printf("%llu", (unsigned long long)warmup_ns[i]);
    }
    putchar('\n');
    printf("ITER_NS=");
    for (int i = 0; i < iters; i++) {
        if (i) putchar(',');
        printf("%llu", (unsigned long long)iter_ns[i]);
    }
    putchar('\n');
}

#endif
