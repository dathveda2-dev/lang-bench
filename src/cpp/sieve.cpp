#include "common.hpp"
#include <bit>
#include <cmath>
#include <memory>

namespace {
constexpr size_t SEG_BYTES = 32768;
constexpr uint64_t SEG_BITS = SEG_BYTES * 8;
constexpr size_t PAT_PERIOD = 3 * 5 * 7 * 11 * 13;

struct SieveRes { uint64_t count, largest; };

SieveRes run_sieve(uint64_t limit) noexcept {
    if (limit < 2) return {0, 0};
    if (limit == 2) return {1, 2};

    uint64_t sq = static_cast<uint64_t>(std::sqrt(static_cast<double>(limit))) + 1;
    std::vector<uint8_t> small_comp(sq + 2, 0);
    std::vector<uint32_t> primes;
    std::vector<uint64_t> next_idx;
    primes.reserve(sq / 2 + 16);
    next_idx.reserve(sq / 2 + 16);

    for (uint64_t i = 3; i <= sq; i += 2) {
        if (!small_comp[i]) {
            if (i > 13) {
                primes.push_back(static_cast<uint32_t>(i));
                next_idx.push_back((i * i - 3) >> 1);
            }
            for (uint64_t j = i * i; j <= sq; j += i * 2) small_comp[j] = 1;
        }
    }

    std::vector<uint8_t> pat(PAT_PERIOD + SEG_BYTES + 64, 0);
    constexpr uint32_t pre[5] = {3, 5, 7, 11, 13};
    uint64_t pat_bits = static_cast<uint64_t>(PAT_PERIOD) * 8ULL;
    for (uint32_t p : pre) {
        for (uint64_t idx = (p - 3) >> 1; idx < pat_bits; idx += p) {
            pat[idx >> 3] |= static_cast<uint8_t>(1u << (idx & 7));
        }
    }
    for (size_t off = PAT_PERIOD; off < PAT_PERIOD + SEG_BYTES; off += PAT_PERIOD) {
        size_t chunk = std::min(PAT_PERIOD, PAT_PERIOD + SEG_BYTES - off);
        std::memcpy(pat.data() + off, pat.data(), chunk);
    }

    alignas(64) uint8_t seg[SEG_BYTES];
    uint64_t total_bits = ((limit - 3) >> 1) + 1;
    uint64_t count = 1, largest = 2;
    for (uint32_t p : pre) {
        if (p <= limit) { count++; largest = p; }
    }

    const size_t nprimes = primes.size();
    for (uint64_t low = 0; low < total_bits; low += SEG_BITS) {
        uint64_t high = std::min(low + SEG_BITS, total_bits);
        uint64_t seg_bits = high - low;
        size_t seg_bytes = static_cast<size_t>((seg_bits + 7) >> 3);

        std::memcpy(seg, pat.data() + ((low >> 3) % PAT_PERIOD), seg_bytes);

        for (size_t k = 0; k < nprimes; ++k) {
            uint64_t j = next_idx[k];
            if (j >= high) continue;
            uint32_t p = primes[k];
            uint64_t loc = j - low;
            while (loc + static_cast<uint64_t>(p) * 3 < seg_bits) {
                seg[loc >> 3] |= static_cast<uint8_t>(1u << (loc & 7)); loc += p;
                seg[loc >> 3] |= static_cast<uint8_t>(1u << (loc & 7)); loc += p;
                seg[loc >> 3] |= static_cast<uint8_t>(1u << (loc & 7)); loc += p;
                seg[loc >> 3] |= static_cast<uint8_t>(1u << (loc & 7)); loc += p;
            }
            while (loc < seg_bits) {
                seg[loc >> 3] |= static_cast<uint8_t>(1u << (loc & 7));
                loc += p;
            }
            next_idx[k] = low + loc;
        }

        uint32_t rem = static_cast<uint32_t>(seg_bits & 7);
        if (rem) seg[seg_bytes - 1] |= static_cast<uint8_t>(~((1u << rem) - 1u));

        size_t full_words = seg_bytes >> 3;
        const auto *wptr = reinterpret_cast<const uint64_t *>(seg);
        uint64_t seg_primes = 0;
        for (size_t w = 0; w < full_words; ++w) seg_primes += std::popcount(~wptr[w]);
        for (size_t b = full_words << 3; b < seg_bytes; ++b) seg_primes += std::popcount(static_cast<uint8_t>(~seg[b]));
        count += seg_primes;

        if (seg_primes > 0) {
            for (ssize_t b = static_cast<ssize_t>(seg_bytes) - 1; b >= 0; --b) {
                uint8_t inv = static_cast<uint8_t>(~seg[b]);
                if (inv) {
                    int bit = 7 - std::countl_zero(inv);
                    uint64_t cand = 2ULL * (low + (static_cast<uint64_t>(b) << 3) + bit) + 3ULL;
                    if (cand <= limit && cand > largest) largest = cand;
                    break;
                }
            }
        }
    }
    return {count, largest};
}
} // namespace

int main(int argc, char **argv) {
    int warmup = 2, iters = 7;
    uint64_t limit = 1000000000ULL;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--limit") == 0 && i + 1 < argc) limit = std::strtoull(argv[++i], nullptr, 10);
    }
    std::vector<uint64_t> w_ns(warmup), i_ns(iters);
    SieveRes res{0, 0};
    for (int w = 0; w < warmup; ++w) {
        uint64_t t0 = bench_now_ns();
        res = run_sieve(limit);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; ++it) {
        uint64_t t0 = bench_now_ns();
        res = run_sieve(limit);
        i_ns[it] = bench_now_ns() - t0;
    }
    char chk[64];
    std::snprintf(chk, sizeof(chk), "%llu:%llu",
                  static_cast<unsigned long long>(res.count), static_cast<unsigned long long>(res.largest));
    bench_print_timings(chk, w_ns, i_ns);
    return 0;
}
