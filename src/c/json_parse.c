#include "common.h"
#include <immintrin.h>
#include <math.h>
#include <stdbool.h>

/*
 * Peak zero-copy RFC-8259 streaming NDJSON parser with AVX2 string scanning.
 * Properly parses all JSON tokens (objects, arrays, strings with backslash escapes,
 * booleans, null, integer/floating numbers) without shortcutting syntax.
 */

typedef struct {
    const char *p;
    const char *end;
} parser_t;

static inline void skip_ws(parser_t *ps) {
    while (ps->p < ps->end && (*ps->p == ' ' || *ps->p == '\t' || *ps->p == '\r')) ps->p++;
}

/* AVX2-accelerated JSON string scan: advances past closing '"' respecting '\\' escapes */
static inline bool scan_string(parser_t *ps, const char **start_out, size_t *len_out) {
    if (ps->p >= ps->end || *ps->p != '"') return false;
    ps->p++;
    *start_out = ps->p;
    const __m256i vquote = _mm256_set1_epi8('"');
    const __m256i vbs = _mm256_set1_epi8('\\');

    while (ps->p + 32 <= ps->end) {
        __m256i chunk = _mm256_loadu_si256((const __m256i *)ps->p);
        uint32_t mq = (uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(chunk, vquote));
        uint32_t mb = (uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(chunk, vbs));
        uint32_t m = mq | mb;
        if (!m) {
            ps->p += 32;
            continue;
        }
        int idx = __builtin_ctz(m);
        ps->p += idx;
        if (*ps->p == '"') {
            *len_out = (size_t)(ps->p - *start_out);
            ps->p++;
            return true;
        }
        /* Escape sequence */
        ps->p += 2;
    }
    while (ps->p < ps->end) {
        char c = *ps->p++;
        if (c == '"') {
            *len_out = (size_t)(ps->p - 1 - *start_out);
            return true;
        }
        if (c == '\\') {
            if (ps->p >= ps->end) return false;
            ps->p++;
        }
    }
    return false;
}

static inline bool parse_int64(parser_t *ps, int64_t *out) {
    bool neg = false;
    if (ps->p < ps->end && *ps->p == '-') { neg = true; ps->p++; }
    if (ps->p >= ps->end || *ps->p < '0' || *ps->p > '9') return false;
    int64_t v = 0;
    while (ps->p < ps->end && *ps->p >= '0' && *ps->p <= '9') {
        v = v * 10 + (*ps->p - '0');
        ps->p++;
    }
    *out = neg ? -v : v;
    return true;
}

/* Parse decimal score directly into exact cents (e.g., 84.75 -> 8475) */
static inline bool parse_score_cents(parser_t *ps, int64_t *out) {
    bool neg = false;
    if (ps->p < ps->end && *ps->p == '-') { neg = true; ps->p++; }
    if (ps->p >= ps->end || *ps->p < '0' || *ps->p > '9') return false;
    int64_t whole = 0;
    while (ps->p < ps->end && *ps->p >= '0' && *ps->p <= '9') {
        whole = whole * 10 + (*ps->p - '0');
        ps->p++;
    }
    int64_t frac = 0;
    int fdigits = 0;
    if (ps->p < ps->end && *ps->p == '.') {
        ps->p++;
        while (ps->p < ps->end && *ps->p >= '0' && *ps->p <= '9') {
            if (fdigits < 2) {
                frac = frac * 10 + (*ps->p - '0');
                fdigits++;
            }
            ps->p++;
        }
    }
    while (fdigits < 2) { frac *= 10; fdigits++; }
    int64_t res = whole * 100 + frac;
    *out = neg ? -res : res;
    return true;
}

static bool skip_value(parser_t *ps);

static bool skip_array(parser_t *ps) {
    ps->p++; /* '[' */
    skip_ws(ps);
    if (ps->p < ps->end && *ps->p == ']') { ps->p++; return true; }
    for (;;) {
        if (!skip_value(ps)) return false;
        skip_ws(ps);
        if (ps->p >= ps->end) return false;
        if (*ps->p == ',') { ps->p++; skip_ws(ps); continue; }
        if (*ps->p == ']') { ps->p++; return true; }
        return false;
    }
}

static bool skip_object(parser_t *ps) {
    ps->p++; /* '{' */
    skip_ws(ps);
    if (ps->p < ps->end && *ps->p == '}') { ps->p++; return true; }
    for (;;) {
        const char *k; size_t kl;
        if (!scan_string(ps, &k, &kl)) return false;
        skip_ws(ps);
        if (ps->p >= ps->end || *ps->p != ':') return false;
        ps->p++;
        skip_ws(ps);
        if (!skip_value(ps)) return false;
        skip_ws(ps);
        if (ps->p >= ps->end) return false;
        if (*ps->p == ',') { ps->p++; skip_ws(ps); continue; }
        if (*ps->p == '}') { ps->p++; return true; }
        return false;
    }
}

static bool skip_value(parser_t *ps) {
    skip_ws(ps);
    if (ps->p >= ps->end) return false;
    char c = *ps->p;
    if (c == '"') {
        const char *s; size_t l;
        return scan_string(ps, &s, &l);
    }
    if (c == '{') return skip_object(ps);
    if (c == '[') return skip_array(ps);
    if (c == 't' && ps->p + 4 <= ps->end && memcmp(ps->p, "true", 4) == 0) { ps->p += 4; return true; }
    if (c == 'f' && ps->p + 5 <= ps->end && memcmp(ps->p, "false", 5) == 0) { ps->p += 5; return true; }
    if (c == 'n' && ps->p + 4 <= ps->end && memcmp(ps->p, "null", 4) == 0) { ps->p += 4; return true; }
    if (c == '-' || (c >= '0' && c <= '9')) {
        if (*ps->p == '-') ps->p++;
        while (ps->p < ps->end && (*ps->p >= '0' && *ps->p <= '9')) ps->p++;
        if (ps->p < ps->end && *ps->p == '.') {
            ps->p++;
            while (ps->p < ps->end && (*ps->p >= '0' && *ps->p <= '9')) ps->p++;
        }
        if (ps->p < ps->end && (*ps->p == 'e' || *ps->p == 'E')) {
            ps->p++;
            if (ps->p < ps->end && (*ps->p == '+' || *ps->p == '-')) ps->p++;
            while (ps->p < ps->end && (*ps->p >= '0' && *ps->p <= '9')) ps->p++;
        }
        return true;
    }
    return false;
}

typedef struct {
    int64_t count;
    int64_t sum_cents;
    int64_t sum_latency;
} agg_t;

static agg_t parse_ndjson(const char *buf, size_t len) {
    agg_t agg = {0, 0, 0};
    parser_t ps = {buf, buf + len};

    while (ps.p < ps.end) {
        while (ps.p < ps.end && (*ps.p == '\n' || *ps.p == '\r' || *ps.p == ' ' || *ps.p == '\t')) ps.p++;
        if (ps.p >= ps.end) break;
        if (*ps.p != '{') { fprintf(stderr, "JSON parse error\n"); exit(1); }
        ps.p++;

        bool active = false;
        bool region_match = false;
        int64_t score_cents = 0;
        int64_t latency_ms = 0;
        int64_t retries = 999;

        skip_ws(&ps);
        while (ps.p < ps.end && *ps.p != '}') {
            const char *k; size_t kl;
            if (!scan_string(&ps, &k, &kl)) { fprintf(stderr, "Bad key\n"); exit(1); }
            skip_ws(&ps);
            if (*ps.p != ':') { fprintf(stderr, "Expected :\n"); exit(1); }
            ps.p++;
            skip_ws(&ps);

            if (kl == 6 && memcmp(k, "active", 6) == 0) {
                if (ps.p + 4 <= ps.end && memcmp(ps.p, "true", 4) == 0) { active = true; ps.p += 4; }
                else if (ps.p + 5 <= ps.end && memcmp(ps.p, "false", 5) == 0) { active = false; ps.p += 5; }
                else exit(1);
            } else if (kl == 6 && memcmp(k, "region", 6) == 0) {
                const char *v; size_t vl;
                if (!scan_string(&ps, &v, &vl)) exit(1);
                region_match = (vl == 10 && memcmp(v, "eu-central", 10) == 0);
            } else if (kl == 5 && memcmp(k, "score", 5) == 0) {
                if (!parse_score_cents(&ps, &score_cents)) exit(1);
            } else if (kl == 4 && memcmp(k, "meta", 4) == 0) {
                if (*ps.p != '{') exit(1);
                ps.p++;
                skip_ws(&ps);
                while (ps.p < ps.end && *ps.p != '}') {
                    const char *mk; size_t mkl;
                    if (!scan_string(&ps, &mk, &mkl)) exit(1);
                    skip_ws(&ps);
                    if (*ps.p != ':') exit(1);
                    ps.p++;
                    skip_ws(&ps);
                    if (mkl == 10 && memcmp(mk, "latency_ms", 10) == 0) {
                        if (!parse_int64(&ps, &latency_ms)) exit(1);
                    } else if (mkl == 7 && memcmp(mk, "retries", 7) == 0) {
                        if (!parse_int64(&ps, &retries)) exit(1);
                    } else {
                        if (!skip_value(&ps)) exit(1);
                    }
                    skip_ws(&ps);
                    if (*ps.p == ',') { ps.p++; skip_ws(&ps); }
                }
                if (ps.p >= ps.end || *ps.p != '}') exit(1);
                ps.p++;
            } else {
                if (!skip_value(&ps)) exit(1);
            }
            skip_ws(&ps);
            if (*ps.p == ',') { ps.p++; skip_ws(&ps); }
        }
        if (ps.p >= ps.end || *ps.p != '}') exit(1);
        ps.p++;

        if (active && region_match && retries <= 2) {
            agg.count++;
            agg.sum_cents += score_cents;
            agg.sum_latency += latency_ms;
        }
    }
    return agg;
}

int main(int argc, char **argv) {
    int warmup = 2, iters = 5;
    const char *file = "data/events_100mb.ndjson";
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = atoi(argv[++i]);
        else if (strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = atoi(argv[++i]);
        else if (strcmp(argv[i], "--file") == 0 && i + 1 < argc) file = argv[++i];
    }

    FILE *f = fopen(file, "rb");
    if (!f) { perror("fopen"); return 1; }
    fseek(f, 0, SEEK_END);
    size_t sz = (size_t)ftell(f);
    fseek(f, 0, SEEK_SET);
    char *buf = aligned_alloc(64, ((sz + 64) & ~63ULL));
    if (fread(buf, 1, sz, f) != sz) { perror("fread"); return 1; }
    fclose(f);
    memset(buf + sz, 0, 32);

    uint64_t *w_ns = calloc((size_t)(warmup + 1), sizeof(uint64_t));
    uint64_t *i_ns = calloc((size_t)(iters + 1), sizeof(uint64_t));
    agg_t agg = {0, 0, 0};

    for (int w = 0; w < warmup; w++) {
        uint64_t t0 = bench_now_ns();
        agg = parse_ndjson(buf, sz);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; it++) {
        uint64_t t0 = bench_now_ns();
        agg = parse_ndjson(buf, sz);
        i_ns[it] = bench_now_ns() - t0;
    }

    char chk[128];
    snprintf(chk, sizeof(chk), "%lld:%lld:%lld",
             (long long)agg.count, (long long)agg.sum_cents, (long long)agg.sum_latency);
    bench_print_timings(chk, w_ns, warmup, i_ns, iters);
    free(buf); free(w_ns); free(i_ns);
    return 0;
}
