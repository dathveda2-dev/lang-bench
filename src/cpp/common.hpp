#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string_view>
#include <vector>

inline uint64_t bench_now_ns() noexcept {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL + static_cast<uint64_t>(ts.tv_nsec);
}

inline uint32_t splitmix32(uint32_t &state) noexcept {
    state += 0x9e3779b9u;
    uint32_t z = state;
    z = (z ^ (z >> 16)) * 0x85ebca6bu;
    z = (z ^ (z >> 13)) * 0xc2b2ae35u;
    return z ^ (z >> 16);
}

inline void bench_print_timings(std::string_view checksum,
                                const std::vector<uint64_t> &warmup_ns,
                                const std::vector<uint64_t> &iter_ns) noexcept {
    std::printf("CHECKSUM=%.*s\n", static_cast<int>(checksum.size()), checksum.data());
    std::printf("WARMUP_NS=");
    for (size_t i = 0; i < warmup_ns.size(); ++i) {
        if (i) std::putchar(',');
        std::printf("%llu", static_cast<unsigned long long>(warmup_ns[i]));
    }
    std::putchar('\n');
    std::printf("ITER_NS=");
    for (size_t i = 0; i < iter_ns.size(); ++i) {
        if (i) std::putchar(',');
        std::printf("%llu", static_cast<unsigned long long>(iter_ns[i]));
    }
    std::putchar('\n');
}
