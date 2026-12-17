#include "common.h"
#include <math.h>

/*
 * Peak L1d-cache-sized (32 KiB) odd-only bit-packed segmented Sieve of Eratosthenes.
 * Pre-sieved 3*5*7*11*13 = 15,015-byte cyclic pattern copied into each segment via memcpy,
 * plus 4x-unrolled inner marking and hardware POPCNT (__builtin_popcountll).
 */

#define SEG_BYTES 32768
#define SEG_BITS  (SEG_BYTES * 8)
#define PAT_PERIOD (3 * 5 * 7 * 11 * 13) /* 15015 bytes (exact odd-bit period) */

typedef struct {
    uint64_t count;
    uint64_t largest;
} sieve_res_t;

static sieve_res_t run_sieve(uint64_t limit) {
    if (limit < 2) return (sieve_res_t){0, 0};
    if (limit == 2) return (sieve_res_t){1, 2};

    uint64_t sq = (uint64_t)sqrt((double)limit) + 1;
    uint8_t *small_comp = calloc(sq + 2, 1);
    uint32_t *primes = malloc((sq / 2 + 16) * sizeof(uint32_t));
    uint64_t *next_idx = malloc((sq / 2 + 16) * sizeof(uint64_t));
    size_t nprimes = 0;

    for (uint64_t i = 3; i <= sq; i += 2) {
        if (!small_comp[i]) {
            if (i > 13) {
                primes[nprimes] = (uint32_t)i;
                next_idx[nprimes] = (i * i - 3) >> 1;
                nprimes++;
            }
            for (uint64_t j = i * i; j <= sq; j += i * 2) small_comp[j] = 1;
        }
    }
    free(small_comp);

    /* Build cyclic pre-sieved pattern for primes 3, 5, 7, 11, 13 */
    uint8_t *pat = calloc(PAT_PERIOD + SEG_BYTES + 64, 1);
    const uint32_t pre[5] = {3, 5, 7, 11, 13};
    uint64_t pat_bits = (uint64_t)PAT_PERIOD * 8ULL;
    for (int k = 0; k < 5; k++) {
        uint32_t p = pre[k];
        /* bit idx i represents odd number 2*i + 3 */
        uint64_t start = (p - 3) >> 1;
        for (uint64_t idx = start; idx < pat_bits; idx += p) {
            pat[idx >> 3] |= (uint8_t)(1u << (idx & 7));
        }
    }
    /* Duplicate prefix so any [offset .. offset + SEG_BYTES] is a single memcpy */
    for (size_t off = PAT_PERIOD; off < PAT_PERIOD + SEG_BYTES; off += PAT_PERIOD) {
        size_t chunk = (PAT_PERIOD + SEG_BYTES - off < PAT_PERIOD) ? (PAT_PERIOD + SEG_BYTES - off) : PAT_PERIOD;
        memcpy(pat + off, pat, chunk);
    }

    uint8_t *seg = aligned_alloc(64, SEG_BYTES);
    uint64_t max_bit = (limit - 3) >> 1; /* inclusive */
    uint64_t total_bits = max_bit + 1;

    uint64_t count = 1; /* prime 2 */
    uint64_t largest = 2;
    /* Account for pre-sieved primes 3, 5, 7, 11, 13 <= limit */
    for (int k = 0; k < 5; k++) {
        if (pre[k] <= limit) {
            count++;
            largest = pre[k];
        }
    }

    for (uint64_t low = 0; low < total_bits; low += SEG_BITS) {
        uint64_t high = low + SEG_BITS;
        if (high > total_bits) high = total_bits;
        uint64_t seg_bits = high - low;
        size_t seg_bytes = (size_t)((seg_bits + 7) >> 3);

        size_t pat_off = (size_t)((low >> 3) % PAT_PERIOD);
        memcpy(seg, pat + pat_off, seg_bytes);

        for (size_t k = 0; k < nprimes; k++) {
            uint64_t j = next_idx[k];
            if (j >= high) continue;
            uint32_t p = primes[k];
            uint64_t loc = j - low;
            uint64_t lim = seg_bits;
            while (loc + (uint64_t)p * 3 < lim) {
                seg[loc >> 3] |= (uint8_t)(1u << (loc & 7)); loc += p;
                seg[loc >> 3] |= (uint8_t)(1u << (loc & 7)); loc += p;
                seg[loc >> 3] |= (uint8_t)(1u << (loc & 7)); loc += p;
                seg[loc >> 3] |= (uint8_t)(1u << (loc & 7)); loc += p;
            }
            while (loc < lim) {
                seg[loc >> 3] |= (uint8_t)(1u << (loc & 7));
                loc += p;
            }
            next_idx[k] = low + loc;
        }

        /* Mask out trailing bits beyond seg_bits in final byte */
        uint32_t rem = (uint32_t)(seg_bits & 7);
        if (rem) {
            seg[seg_bytes - 1] |= (uint8_t)(~((1u << rem) - 1u));
        }
        /* Zero-pad tail to 8-byte boundary for 64-bit POPCNT */
        size_t full_words = seg_bytes >> 3;
        const uint64_t *wptr = (const uint64_t *)seg;
        uint64_t seg_primes = 0;
        for (size_t w = 0; w < full_words; w++) {
            seg_primes += (uint64_t)__builtin_popcountll(~wptr[w]);
        }
        for (size_t b = full_words << 3; b < seg_bytes; b++) {
            seg_primes += (uint64_t)__builtin_popcount((uint32_t)(uint8_t)(~seg[b]));
        }
        count += seg_primes;

        /* Track largest prime in final segment(s) */
        if (seg_primes > 0) {
            for (ssize_t b = (ssize_t)seg_bytes - 1; b >= 0; b--) {
                uint8_t inv = (uint8_t)(~seg[b]);
                if (inv) {
                    int bit = 31 - __builtin_clz((uint32_t)inv);
                    uint64_t idx = low + ((uint64_t)b << 3) + (uint64_t)bit;
                    uint64_t cand = 2ULL * idx + 3ULL;
                    if (cand <= limit && cand > largest) largest = cand;
                    break;
                }
            }
        }
    }

    free(seg);
    free(pat);
    free(primes);
    free(next_idx);
    return (sieve_res_t){count, largest};
}

int main(int argc, char **argv) {
    int warmup = 2, iters = 7;
    uint64_t limit = 1000000000ULL;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = atoi(argv[++i]);
        else if (strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = atoi(argv[++i]);
        else if (strcmp(argv[i], "--limit") == 0 && i + 1 < argc) limit = strtoull(argv[++i], NULL, 10);
    }
    uint64_t *w_ns = calloc((size_t)(warmup + 1), sizeof(uint64_t));
    uint64_t *i_ns = calloc((size_t)(iters + 1), sizeof(uint64_t));
    sieve_res_t res = {0, 0};

    for (int w = 0; w < warmup; w++) {
        uint64_t t0 = bench_now_ns();
        res = run_sieve(limit);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; it++) {
        uint64_t t0 = bench_now_ns();
        res = run_sieve(limit);
        i_ns[it] = bench_now_ns() - t0;
    }

    char chk[64];
    snprintf(chk, sizeof(chk), "%llu:%llu", (unsigned long long)res.count, (unsigned long long)res.largest);
    bench_print_timings(chk, w_ns, warmup, i_ns, iters);
    free(w_ns);
    free(i_ns);
    return 0;
}
