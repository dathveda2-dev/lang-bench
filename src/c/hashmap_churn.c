#include "common.h"
#include <immintrin.h>

/*
 * Peak C SwissTable (16-way SSE2/AVX2 SIMD control-byte probing) for both:
 *   Phase A: u64 -> u32 churn (524,288 keyspace, insert/lookup/delete)
 *   Phase B: short-string -> u32 churn (262,144 keyspace, insert/lookup/delete)
 * Uses identical splitmix32 sequence across all languages.
 */

#define CTRL_EMPTY   ((int8_t)-128) /* 0x80 */
#define CTRL_DELETED ((int8_t)-2)   /* 0xFE */

static inline uint64_t hash_u64(uint64_t k) {
    k ^= k >> 33;
    k *= 0xff51afd7ed558ccdULL;
    k ^= k >> 33;
    k *= 0xc4ceb9fe1a85ec53ULL;
    return k ^ (k >> 33);
}

static inline uint64_t hash_bytes(const char *s, size_t len) {
    uint64_t h = 0xcbf29ce484222325ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint8_t)s[i];
        h *= 0x100000001b3ULL;
    }
    return h ^ (h >> 32);
}

/* ---- SwissTable u64 -> u32 ---- */
typedef struct {
    uint64_t key;
    uint32_t val;
} u64_slot_t;

typedef struct {
    int8_t *ctrl;
    u64_slot_t *slots;
    size_t mask;
    size_t cap;
    size_t len;
    size_t growth_left;
} u64_map_t;

static void u64_map_alloc(u64_map_t *m, size_t cap) {
    m->cap = cap;
    m->mask = cap - 1;
    m->len = 0;
    m->growth_left = (cap * 7) / 8;
    m->ctrl = aligned_alloc(64, cap + 16);
    memset(m->ctrl, (uint8_t)CTRL_EMPTY, cap + 16);
    m->slots = aligned_alloc(64, cap * sizeof(u64_slot_t));
}

static void u64_map_free(u64_map_t *m) {
    free(m->ctrl);
    free(m->slots);
}

static inline void u64_set_ctrl(u64_map_t *m, size_t i, int8_t c) {
    m->ctrl[i] = c;
    if (i < 16) m->ctrl[i + m->cap] = c;
}

static void u64_map_rehash(u64_map_t *m, size_t new_cap);

static inline void u64_map_insert(u64_map_t *m, uint64_t key, uint32_t val) {
    if (__builtin_expect(m->growth_left == 0, 0)) {
        size_t next = (m->len * 2 > m->cap) ? (m->cap * 2) : m->cap;
        u64_map_rehash(m, next);
    }
    uint64_t h = hash_u64(key);
    int8_t h2 = (int8_t)(h & 0x7F);
    __m128i vh2 = _mm_set1_epi8(h2);
    __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
    size_t pos = (size_t)(h >> 7) & m->mask;
    size_t first_del = (size_t)-1;

    for (;;) {
        __m128i g = _mm_loadu_si128((const __m128i *)(m->ctrl + pos));
        uint32_t match = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2));
        while (match) {
            int bit = __builtin_ctz(match);
            size_t idx = (pos + (size_t)bit) & m->mask;
            if (m->slots[idx].key == key) {
                m->slots[idx].val = val;
                return;
            }
            match &= match - 1;
        }
        uint32_t empty = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty));
        if (first_del == (size_t)-1) {
            uint32_t del = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, _mm_set1_epi8(CTRL_DELETED)));
            if (del) first_del = (pos + (size_t)__builtin_ctz(del)) & m->mask;
        }
        if (empty) {
            size_t target = (first_del != (size_t)-1) ? first_del : ((pos + (size_t)__builtin_ctz(empty)) & m->mask);
            if (m->ctrl[target] == CTRL_EMPTY) m->growth_left--;
            u64_set_ctrl(m, target, h2);
            m->slots[target].key = key;
            m->slots[target].val = val;
            m->len++;
            return;
        }
        pos = (pos + 16) & m->mask;
    }
}

static void u64_map_rehash(u64_map_t *m, size_t new_cap) {
    u64_map_t nm;
    u64_map_alloc(&nm, new_cap);
    for (size_t i = 0; i < m->cap; i++) {
        if (m->ctrl[i] >= 0) {
            u64_map_insert(&nm, m->slots[i].key, m->slots[i].val);
        }
    }
    u64_map_free(m);
    *m = nm;
}

static inline int u64_map_get(const u64_map_t *m, uint64_t key, uint32_t *out) {
    uint64_t h = hash_u64(key);
    int8_t h2 = (int8_t)(h & 0x7F);
    __m128i vh2 = _mm_set1_epi8(h2);
    __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
    size_t pos = (size_t)(h >> 7) & m->mask;
    for (;;) {
        __m128i g = _mm_loadu_si128((const __m128i *)(m->ctrl + pos));
        uint32_t match = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2));
        while (match) {
            int bit = __builtin_ctz(match);
            size_t idx = (pos + (size_t)bit) & m->mask;
            if (m->slots[idx].key == key) {
                *out = m->slots[idx].val;
                return 1;
            }
            match &= match - 1;
        }
        if (_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty))) return 0;
        pos = (pos + 16) & m->mask;
    }
}

static inline void u64_map_delete(u64_map_t *m, uint64_t key) {
    uint64_t h = hash_u64(key);
    int8_t h2 = (int8_t)(h & 0x7F);
    __m128i vh2 = _mm_set1_epi8(h2);
    __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
    size_t pos = (size_t)(h >> 7) & m->mask;
    for (;;) {
        __m128i g = _mm_loadu_si128((const __m128i *)(m->ctrl + pos));
        uint32_t match = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2));
        while (match) {
            int bit = __builtin_ctz(match);
            size_t idx = (pos + (size_t)bit) & m->mask;
            if (m->slots[idx].key == key) {
                u64_set_ctrl(m, idx, CTRL_DELETED);
                m->len--;
                return;
            }
            match &= match - 1;
        }
        if (_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty))) return;
        pos = (pos + 16) & m->mask;
    }
}

/* ---- SwissTable string -> u32 ---- */
typedef struct {
    const char *ptr;
    uint32_t len;
    uint32_t val;
} str_slot_t;

typedef struct {
    int8_t *ctrl;
    str_slot_t *slots;
    size_t mask;
    size_t cap;
    size_t len;
    size_t growth_left;
} str_map_t;

static void str_map_alloc(str_map_t *m, size_t cap) {
    m->cap = cap;
    m->mask = cap - 1;
    m->len = 0;
    m->growth_left = (cap * 7) / 8;
    m->ctrl = aligned_alloc(64, cap + 16);
    memset(m->ctrl, (uint8_t)CTRL_EMPTY, cap + 16);
    m->slots = aligned_alloc(64, cap * sizeof(str_slot_t));
}

static void str_map_free(str_map_t *m) {
    free(m->ctrl);
    free(m->slots);
}

static inline void str_set_ctrl(str_map_t *m, size_t i, int8_t c) {
    m->ctrl[i] = c;
    if (i < 16) m->ctrl[i + m->cap] = c;
}

static void str_map_rehash(str_map_t *m, size_t new_cap);

static inline void str_map_insert(str_map_t *m, const char *s, uint32_t len, uint32_t val) {
    if (__builtin_expect(m->growth_left == 0, 0)) {
        size_t next = (m->len * 2 > m->cap) ? (m->cap * 2) : m->cap;
        str_map_rehash(m, next);
    }
    uint64_t h = hash_bytes(s, len);
    int8_t h2 = (int8_t)(h & 0x7F);
    __m128i vh2 = _mm_set1_epi8(h2);
    __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
    size_t pos = (size_t)(h >> 7) & m->mask;
    size_t first_del = (size_t)-1;

    for (;;) {
        __m128i g = _mm_loadu_si128((const __m128i *)(m->ctrl + pos));
        uint32_t match = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2));
        while (match) {
            int bit = __builtin_ctz(match);
            size_t idx = (pos + (size_t)bit) & m->mask;
            if (m->slots[idx].len == len && memcmp(m->slots[idx].ptr, s, len) == 0) {
                m->slots[idx].val = val;
                return;
            }
            match &= match - 1;
        }
        uint32_t empty = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty));
        if (first_del == (size_t)-1) {
            uint32_t del = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, _mm_set1_epi8(CTRL_DELETED)));
            if (del) first_del = (pos + (size_t)__builtin_ctz(del)) & m->mask;
        }
        if (empty) {
            size_t target = (first_del != (size_t)-1) ? first_del : ((pos + (size_t)__builtin_ctz(empty)) & m->mask);
            if (m->ctrl[target] == CTRL_EMPTY) m->growth_left--;
            str_set_ctrl(m, target, h2);
            m->slots[target].ptr = s;
            m->slots[target].len = len;
            m->slots[target].val = val;
            m->len++;
            return;
        }
        pos = (pos + 16) & m->mask;
    }
}

static void str_map_rehash(str_map_t *m, size_t new_cap) {
    str_map_t nm;
    str_map_alloc(&nm, new_cap);
    for (size_t i = 0; i < m->cap; i++) {
        if (m->ctrl[i] >= 0) {
            str_map_insert(&nm, m->slots[i].ptr, m->slots[i].len, m->slots[i].val);
        }
    }
    str_map_free(m);
    *m = nm;
}

static inline int str_map_get(const str_map_t *m, const char *s, uint32_t len, uint32_t *out) {
    uint64_t h = hash_bytes(s, len);
    int8_t h2 = (int8_t)(h & 0x7F);
    __m128i vh2 = _mm_set1_epi8(h2);
    __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
    size_t pos = (size_t)(h >> 7) & m->mask;
    for (;;) {
        __m128i g = _mm_loadu_si128((const __m128i *)(m->ctrl + pos));
        uint32_t match = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2));
        while (match) {
            int bit = __builtin_ctz(match);
            size_t idx = (pos + (size_t)bit) & m->mask;
            if (m->slots[idx].len == len && memcmp(m->slots[idx].ptr, s, len) == 0) {
                *out = m->slots[idx].val;
                return 1;
            }
            match &= match - 1;
        }
        if (_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty))) return 0;
        pos = (pos + 16) & m->mask;
    }
}

static inline void str_map_delete(str_map_t *m, const char *s, uint32_t len) {
    uint64_t h = hash_bytes(s, len);
    int8_t h2 = (int8_t)(h & 0x7F);
    __m128i vh2 = _mm_set1_epi8(h2);
    __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
    size_t pos = (size_t)(h >> 7) & m->mask;
    for (;;) {
        __m128i g = _mm_loadu_si128((const __m128i *)(m->ctrl + pos));
        uint32_t match = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2));
        while (match) {
            int bit = __builtin_ctz(match);
            size_t idx = (pos + (size_t)bit) & m->mask;
            if (m->slots[idx].len == len && memcmp(m->slots[idx].ptr, s, len) == 0) {
                str_set_ctrl(m, idx, CTRL_DELETED);
                m->len--;
                return;
            }
            match &= match - 1;
        }
        if (_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty))) return;
        pos = (pos + 16) & m->mask;
    }
}

#define STR_POOL_N 262144

typedef struct {
    char *buf;
    const char **ptrs;
    uint32_t *lens;
} str_pool_t;

static void init_str_pool(str_pool_t *p, uint32_t seed) {
    p->buf = malloc(STR_POOL_N * 24);
    p->ptrs = malloc(STR_POOL_N * sizeof(char *));
    p->lens = malloc(STR_POOL_N * sizeof(uint32_t));
    uint32_t st = seed ^ 0xCAFEBABEu;
    char *cur = p->buf;
    for (int i = 0; i < STR_POOL_N; i++) {
        uint32_t r = splitmix32(&st);
        int n = snprintf(cur, 24, "k_%08x_%x", r, i & 0xFF);
        p->ptrs[i] = cur;
        p->lens[i] = (uint32_t)n;
        cur += n + 1;
    }
}

static uint32_t run_churn(int64_t ops, uint32_t seed, const str_pool_t *pool) {
    int64_t half = ops / 2;
    uint32_t st = seed;
    uint32_t acc = 0;

    /* Phase A: u64 -> u32 */
    u64_map_t umap;
    u64_map_alloc(&umap, 1 << 19);
    for (int64_t i = 0; i < half; i++) {
        uint32_t r = splitmix32(&st);
        uint32_t idx = r & 0x7FFFFu;
        uint64_t key = ((uint64_t)idx << 20) | (uint64_t)(idx ^ 0x5A5A5u);
        uint32_t act = (r >> 30) & 3u;
        if (act < 2u) {
            u64_map_insert(&umap, key, r);
        } else if (act == 2u) {
            uint32_t v = 0;
            if (u64_map_get(&umap, key, &v)) acc += v;
        } else {
            u64_map_delete(&umap, key);
        }
    }
    for (size_t i = 0; i < umap.cap; i++) {
        if (umap.ctrl[i] >= 0) acc += umap.slots[i].val;
    }
    u64_map_free(&umap);

    /* Phase B: short string -> u32 */
    str_map_t smap;
    str_map_alloc(&smap, 1 << 18);
    for (int64_t i = 0; i < half; i++) {
        uint32_t r = splitmix32(&st);
        uint32_t idx = r & 0x3FFFFu;
        uint32_t act = (r >> 30) & 3u;
        const char *k = pool->ptrs[idx];
        uint32_t kl = pool->lens[idx];
        if (act < 2u) {
            str_map_insert(&smap, k, kl, r);
        } else if (act == 2u) {
            uint32_t v = 0;
            if (str_map_get(&smap, k, kl, &v)) acc += v;
        } else {
            str_map_delete(&smap, k, kl);
        }
    }
    for (size_t i = 0; i < smap.cap; i++) {
        if (smap.ctrl[i] >= 0) acc += smap.slots[i].val;
    }
    str_map_free(&smap);
    return acc;
}

int main(int argc, char **argv) {
    int warmup = 2, iters = 5;
    int64_t ops = 10000000;
    uint32_t seed = 42;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = atoi(argv[++i]);
        else if (strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = atoi(argv[++i]);
        else if (strcmp(argv[i], "--ops") == 0 && i + 1 < argc) ops = atoll(argv[++i]);
        else if (strcmp(argv[i], "--seed") == 0 && i + 1 < argc) seed = (uint32_t)strtoul(argv[++i], NULL, 10);
    }

    str_pool_t pool;
    init_str_pool(&pool, seed);

    uint64_t *w_ns = calloc((size_t)(warmup + 1), sizeof(uint64_t));
    uint64_t *i_ns = calloc((size_t)(iters + 1), sizeof(uint64_t));
    uint32_t acc = 0;

    for (int w = 0; w < warmup; w++) {
        uint64_t t0 = bench_now_ns();
        acc = run_churn(ops, seed, &pool);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; it++) {
        uint64_t t0 = bench_now_ns();
        acc = run_churn(ops, seed, &pool);
        i_ns[it] = bench_now_ns() - t0;
    }

    char chk[32];
    snprintf(chk, sizeof(chk), "%08x", acc);
    bench_print_timings(chk, w_ns, warmup, i_ns, iters);
    free(pool.buf); free(pool.ptrs); free(pool.lens);
    free(w_ns); free(i_ns);
    return 0;
}
