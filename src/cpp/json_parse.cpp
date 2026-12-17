#include "common.hpp"
#include <immintrin.h>

namespace {
struct Parser {
    const char *p;
    const char *end;

    inline void skip_ws() noexcept {
        while (p < end && (*p == ' ' || *p == '\t' || *p == '\r')) ++p;
    }

    inline bool scan_string(std::string_view &out) noexcept {
        if (p >= end || *p != '"') return false;
        ++p;
        const char *start = p;
        const __m256i vq = _mm256_set1_epi8('"');
        const __m256i vb = _mm256_set1_epi8('\\');
        while (p + 32 <= end) {
            __m256i c = _mm256_loadu_si256(reinterpret_cast<const __m256i *>(p));
            uint32_t m = static_cast<uint32_t>(_mm256_movemask_epi8(_mm256_cmpeq_epi8(c, vq))) |
                         static_cast<uint32_t>(_mm256_movemask_epi8(_mm256_cmpeq_epi8(c, vb)));
            if (!m) { p += 32; continue; }
            p += __builtin_ctz(m);
            if (*p == '"') {
                out = std::string_view(start, static_cast<size_t>(p - start));
                ++p;
                return true;
            }
            p += 2;
        }
        while (p < end) {
            char ch = *p++;
            if (ch == '"') { out = std::string_view(start, static_cast<size_t>(p - 1 - start)); return true; }
            if (ch == '\\') { if (p >= end) return false; ++p; }
        }
        return false;
    }

    inline bool parse_int64(int64_t &out) noexcept {
        bool neg = false;
        if (p < end && *p == '-') { neg = true; ++p; }
        if (p >= end || *p < '0' || *p > '9') return false;
        int64_t v = 0;
        while (p < end && *p >= '0' && *p <= '9') v = v * 10 + (*p++ - '0');
        out = neg ? -v : v;
        return true;
    }

    inline bool parse_score_cents(int64_t &out) noexcept {
        bool neg = false;
        if (p < end && *p == '-') { neg = true; ++p; }
        if (p >= end || *p < '0' || *p > '9') return false;
        int64_t whole = 0, frac = 0;
        int fd = 0;
        while (p < end && *p >= '0' && *p <= '9') whole = whole * 10 + (*p++ - '0');
        if (p < end && *p == '.') {
            ++p;
            while (p < end && *p >= '0' && *p <= '9') {
                if (fd < 2) { frac = frac * 10 + (*p - '0'); ++fd; }
                ++p;
            }
        }
        while (fd < 2) { frac *= 10; ++fd; }
        out = neg ? -(whole * 100 + frac) : (whole * 100 + frac);
        return true;
    }

    bool skip_value() noexcept {
        skip_ws();
        if (p >= end) return false;
        char c = *p;
        if (c == '"') { std::string_view sv; return scan_string(sv); }
        if (c == '{') {
            ++p; skip_ws();
            if (p < end && *p == '}') { ++p; return true; }
            for (;;) {
                std::string_view k;
                if (!scan_string(k)) return false;
                skip_ws(); if (p >= end || *p != ':') return false; ++p;
                if (!skip_value()) return false;
                skip_ws(); if (p >= end) return false;
                if (*p == ',') { ++p; skip_ws(); continue; }
                if (*p == '}') { ++p; return true; }
                return false;
            }
        }
        if (c == '[') {
            ++p; skip_ws();
            if (p < end && *p == ']') { ++p; return true; }
            for (;;) {
                if (!skip_value()) return false;
                skip_ws(); if (p >= end) return false;
                if (*p == ',') { ++p; skip_ws(); continue; }
                if (*p == ']') { ++p; return true; }
                return false;
            }
        }
        if (c == 't' && p + 4 <= end && std::memcmp(p, "true", 4) == 0) { p += 4; return true; }
        if (c == 'f' && p + 5 <= end && std::memcmp(p, "false", 5) == 0) { p += 5; return true; }
        if (c == 'n' && p + 4 <= end && std::memcmp(p, "null", 4) == 0) { p += 4; return true; }
        if (c == '-' || (c >= '0' && c <= '9')) {
            if (*p == '-') ++p;
            while (p < end && *p >= '0' && *p <= '9') ++p;
            if (p < end && *p == '.') { ++p; while (p < end && *p >= '0' && *p <= '9') ++p; }
            if (p < end && (*p == 'e' || *p == 'E')) {
                ++p; if (p < end && (*p == '+' || *p == '-')) ++p;
                while (p < end && *p >= '0' && *p <= '9') ++p;
            }
            return true;
        }
        return false;
    }
};

struct Agg { int64_t count, sum_cents, sum_latency; };

Agg parse_ndjson(const char *buf, size_t len) noexcept {
    Agg agg{0, 0, 0};
    Parser ps{buf, buf + len};
    while (ps.p < ps.end) {
        while (ps.p < ps.end && (*ps.p == '\n' || *ps.p == '\r' || *ps.p == ' ' || *ps.p == '\t')) ++ps.p;
        if (ps.p >= ps.end) break;
        if (*ps.p++ != '{') std::exit(1);

        bool active = false, region_ok = false;
        int64_t score_cents = 0, latency_ms = 0, retries = 999;
        ps.skip_ws();
        while (ps.p < ps.end && *ps.p != '}') {
            std::string_view k;
            if (!ps.scan_string(k)) std::exit(1);
            ps.skip_ws(); if (*ps.p++ != ':') std::exit(1);
            ps.skip_ws();
            if (k == "active") {
                if (ps.p + 4 <= ps.end && std::memcmp(ps.p, "true", 4) == 0) { active = true; ps.p += 4; }
                else if (ps.p + 5 <= ps.end && std::memcmp(ps.p, "false", 5) == 0) { active = false; ps.p += 5; }
                else std::exit(1);
            } else if (k == "region") {
                std::string_view v;
                if (!ps.scan_string(v)) std::exit(1);
                region_ok = (v == "eu-central");
            } else if (k == "score") {
                if (!ps.parse_score_cents(score_cents)) std::exit(1);
            } else if (k == "meta") {
                if (*ps.p++ != '{') std::exit(1);
                ps.skip_ws();
                while (ps.p < ps.end && *ps.p != '}') {
                    std::string_view mk;
                    if (!ps.scan_string(mk)) std::exit(1);
                    ps.skip_ws(); if (*ps.p++ != ':') std::exit(1);
                    ps.skip_ws();
                    if (mk == "latency_ms") { if (!ps.parse_int64(latency_ms)) std::exit(1); }
                    else if (mk == "retries") { if (!ps.parse_int64(retries)) std::exit(1); }
                    else { if (!ps.skip_value()) std::exit(1); }
                    ps.skip_ws();
                    if (*ps.p == ',') { ++ps.p; ps.skip_ws(); }
                }
                if (ps.p >= ps.end || *ps.p++ != '}') std::exit(1);
            } else {
                if (!ps.skip_value()) std::exit(1);
            }
            ps.skip_ws();
            if (*ps.p == ',') { ++ps.p; ps.skip_ws(); }
        }
        if (ps.p >= ps.end || *ps.p++ != '}') std::exit(1);
        if (active && region_ok && retries <= 2) {
            agg.count++;
            agg.sum_cents += score_cents;
            agg.sum_latency += latency_ms;
        }
    }
    return agg;
}
} // namespace

int main(int argc, char **argv) {
    int warmup = 2, iters = 5;
    const char *file = "data/events_100mb.ndjson";
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--file") == 0 && i + 1 < argc) file = argv[++i];
    }
    FILE *f = std::fopen(file, "rb");
    if (!f) { std::perror("fopen"); return 1; }
    std::fseek(f, 0, SEEK_END);
    size_t sz = static_cast<size_t>(std::ftell(f));
    std::fseek(f, 0, SEEK_SET);
    auto *buf = static_cast<char *>(std::aligned_alloc(64, (sz + 64) & ~63ULL));
    if (std::fread(buf, 1, sz, f) != sz) { std::perror("fread"); return 1; }
    std::fclose(f);
    std::memset(buf + sz, 0, 32);

    std::vector<uint64_t> w_ns(warmup), i_ns(iters);
    Agg agg{0, 0, 0};
    for (int w = 0; w < warmup; ++w) {
        uint64_t t0 = bench_now_ns();
        agg = parse_ndjson(buf, sz);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; ++it) {
        uint64_t t0 = bench_now_ns();
        agg = parse_ndjson(buf, sz);
        i_ns[it] = bench_now_ns() - t0;
    }
    char chk[128];
    std::snprintf(chk, sizeof(chk), "%lld:%lld:%lld",
                  static_cast<long long>(agg.count), static_cast<long long>(agg.sum_cents), static_cast<long long>(agg.sum_latency));
    bench_print_timings(chk, w_ns, i_ns);
    std::free(buf);
    return 0;
}
