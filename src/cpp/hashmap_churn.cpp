#include "common.hpp"
#include <immintrin.h>

namespace {
constexpr int8_t CTRL_EMPTY = -128;
constexpr int8_t CTRL_DELETED = -2;

struct U64Hash {
    static inline uint64_t hash(uint64_t k) noexcept {
        k ^= k >> 33; k *= 0xff51afd7ed558ccdULL;
        k ^= k >> 33; k *= 0xc4ceb9fe1a85ec53ULL;
        return k ^ (k >> 33);
    }
    static inline bool eq(uint64_t a, uint64_t b) noexcept { return a == b; }
};

struct StrKey {
    const char *ptr;
    uint32_t len;
};

struct StrHash {
    static inline uint64_t hash(StrKey s) noexcept {
        uint64_t h = 0xcbf29ce484222325ULL;
        for (uint32_t i = 0; i < s.len; ++i) {
            h ^= static_cast<uint8_t>(s.ptr[i]);
            h *= 0x100000001b3ULL;
        }
        return h ^ (h >> 32);
    }
    static inline bool eq(StrKey a, StrKey b) noexcept {
        return a.len == b.len && std::memcmp(a.ptr, b.ptr, a.len) == 0;
    }
};

template <typename K, typename V, typename Traits>
class SwissMap {
    struct Slot { K key; V val; };
    int8_t *ctrl_ = nullptr;
    Slot *slots_ = nullptr;
    size_t cap_ = 0, mask_ = 0, len_ = 0, growth_left_ = 0;

    inline void set_ctrl(size_t i, int8_t c) noexcept {
        ctrl_[i] = c;
        if (i < 16) ctrl_[i + cap_] = c;
    }

    void alloc(size_t cap) noexcept {
        cap_ = cap; mask_ = cap - 1; len_ = 0; growth_left_ = (cap * 7) / 8;
        ctrl_ = static_cast<int8_t *>(std::aligned_alloc(64, cap + 16));
        std::memset(ctrl_, static_cast<uint8_t>(CTRL_EMPTY), cap + 16);
        slots_ = static_cast<Slot *>(std::aligned_alloc(64, cap * sizeof(Slot)));
    }

    void rehash(size_t new_cap) noexcept {
        SwissMap nm(new_cap);
        for (size_t i = 0; i < cap_; ++i)
            if (ctrl_[i] >= 0) nm.insert(slots_[i].key, slots_[i].val);
        std::free(ctrl_); std::free(slots_);
        ctrl_ = nm.ctrl_; slots_ = nm.slots_;
        cap_ = nm.cap_; mask_ = nm.mask_; len_ = nm.len_; growth_left_ = nm.growth_left_;
        nm.ctrl_ = nullptr; nm.slots_ = nullptr;
    }

public:
    explicit SwissMap(size_t init_cap) noexcept { alloc(init_cap); }
    ~SwissMap() noexcept { std::free(ctrl_); std::free(slots_); }
    SwissMap(const SwissMap &) = delete;
    SwissMap &operator=(const SwissMap &) = delete;

    inline void insert(K key, V val) noexcept {
        if (__builtin_expect(growth_left_ == 0, 0)) rehash((len_ * 2 > cap_) ? cap_ * 2 : cap_);
        uint64_t h = Traits::hash(key);
        int8_t h2 = static_cast<int8_t>(h & 0x7F);
        __m128i vh2 = _mm_set1_epi8(h2);
        __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
        size_t pos = static_cast<size_t>(h >> 7) & mask_;
        size_t first_del = static_cast<size_t>(-1);
        for (;;) {
            __m128i g = _mm_loadu_si128(reinterpret_cast<const __m128i *>(ctrl_ + pos));
            uint32_t match = static_cast<uint32_t>(_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2)));
            while (match) {
                size_t idx = (pos + static_cast<size_t>(__builtin_ctz(match))) & mask_;
                if (Traits::eq(slots_[idx].key, key)) { slots_[idx].val = val; return; }
                match &= match - 1;
            }
            uint32_t empty = static_cast<uint32_t>(_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty)));
            if (first_del == static_cast<size_t>(-1)) {
                uint32_t del = static_cast<uint32_t>(_mm_movemask_epi8(_mm_cmpeq_epi8(g, _mm_set1_epi8(CTRL_DELETED))));
                if (del) first_del = (pos + static_cast<size_t>(__builtin_ctz(del))) & mask_;
            }
            if (empty) {
                size_t target = (first_del != static_cast<size_t>(-1)) ? first_del : ((pos + static_cast<size_t>(__builtin_ctz(empty))) & mask_);
                if (ctrl_[target] == CTRL_EMPTY) growth_left_--;
                set_ctrl(target, h2);
                slots_[target] = {key, val};
                len_++;
                return;
            }
            pos = (pos + 16) & mask_;
        }
    }

    inline bool get(K key, V &out) const noexcept {
        uint64_t h = Traits::hash(key);
        int8_t h2 = static_cast<int8_t>(h & 0x7F);
        __m128i vh2 = _mm_set1_epi8(h2);
        __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
        size_t pos = static_cast<size_t>(h >> 7) & mask_;
        for (;;) {
            __m128i g = _mm_loadu_si128(reinterpret_cast<const __m128i *>(ctrl_ + pos));
            uint32_t match = static_cast<uint32_t>(_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2)));
            while (match) {
                size_t idx = (pos + static_cast<size_t>(__builtin_ctz(match))) & mask_;
                if (Traits::eq(slots_[idx].key, key)) { out = slots_[idx].val; return true; }
                match &= match - 1;
            }
            if (_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty))) return false;
            pos = (pos + 16) & mask_;
        }
    }

    inline void erase(K key) noexcept {
        uint64_t h = Traits::hash(key);
        int8_t h2 = static_cast<int8_t>(h & 0x7F);
        __m128i vh2 = _mm_set1_epi8(h2);
        __m128i vempty = _mm_set1_epi8(CTRL_EMPTY);
        size_t pos = static_cast<size_t>(h >> 7) & mask_;
        for (;;) {
            __m128i g = _mm_loadu_si128(reinterpret_cast<const __m128i *>(ctrl_ + pos));
            uint32_t match = static_cast<uint32_t>(_mm_movemask_epi8(_mm_cmpeq_epi8(g, vh2)));
            while (match) {
                size_t idx = (pos + static_cast<size_t>(__builtin_ctz(match))) & mask_;
                if (Traits::eq(slots_[idx].key, key)) { set_ctrl(idx, CTRL_DELETED); len_--; return; }
                match &= match - 1;
            }
            if (_mm_movemask_epi8(_mm_cmpeq_epi8(g, vempty))) return;
            pos = (pos + 16) & mask_;
        }
    }

    uint32_t sum_values() const noexcept {
        uint32_t s = 0;
        for (size_t i = 0; i < cap_; ++i) if (ctrl_[i] >= 0) s += slots_[i].val;
        return s;
    }
};

constexpr int STR_POOL_N = 262144;

uint32_t run_churn(int64_t ops, uint32_t seed, const std::vector<StrKey> &pool) noexcept {
    int64_t half = ops / 2;
    uint32_t st = seed, acc = 0;
    {
        SwissMap<uint64_t, uint32_t, U64Hash> umap(1 << 19);
        for (int64_t i = 0; i < half; ++i) {
            uint32_t r = splitmix32(st);
            uint32_t idx = r & 0x7FFFFu;
            uint64_t key = (static_cast<uint64_t>(idx) << 20) | static_cast<uint64_t>(idx ^ 0x5A5A5u);
            uint32_t act = (r >> 30) & 3u;
            if (act < 2u) umap.insert(key, r);
            else if (act == 2u) { uint32_t v = 0; if (umap.get(key, v)) acc += v; }
            else umap.erase(key);
        }
        acc += umap.sum_values();
    }
    {
        SwissMap<StrKey, uint32_t, StrHash> smap(1 << 18);
        for (int64_t i = 0; i < half; ++i) {
            uint32_t r = splitmix32(st);
            uint32_t idx = r & 0x3FFFFu;
            uint32_t act = (r >> 30) & 3u;
            StrKey k = pool[idx];
            if (act < 2u) smap.insert(k, r);
            else if (act == 2u) { uint32_t v = 0; if (smap.get(k, v)) acc += v; }
            else smap.erase(k);
        }
        acc += smap.sum_values();
    }
    return acc;
}
} // namespace

int main(int argc, char **argv) {
    int warmup = 2, iters = 5;
    int64_t ops = 10000000;
    uint32_t seed = 42;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--ops") == 0 && i + 1 < argc) ops = std::atoll(argv[++i]);
        else if (std::strcmp(argv[i], "--seed") == 0 && i + 1 < argc) seed = static_cast<uint32_t>(std::strtoul(argv[++i], nullptr, 10));
    }

    std::vector<char> sbuf(STR_POOL_N * 24);
    std::vector<StrKey> pool(STR_POOL_N);
    uint32_t st = seed ^ 0xCAFEBABEu;
    char *cur = sbuf.data();
    for (int i = 0; i < STR_POOL_N; ++i) {
        uint32_t r = splitmix32(st);
        int n = std::snprintf(cur, 24, "k_%08x_%x", r, i & 0xFF);
        pool[i] = {cur, static_cast<uint32_t>(n)};
        cur += n + 1;
    }

    std::vector<uint64_t> w_ns(warmup), i_ns(iters);
    uint32_t acc = 0;
    for (int w = 0; w < warmup; ++w) {
        uint64_t t0 = bench_now_ns();
        acc = run_churn(ops, seed, pool);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; ++it) {
        uint64_t t0 = bench_now_ns();
        acc = run_churn(ops, seed, pool);
        i_ns[it] = bench_now_ns() - t0;
    }
    char chk[32];
    std::snprintf(chk, sizeof(chk), "%08x", acc);
    bench_print_timings(chk, w_ns, i_ns);
    return 0;
}
