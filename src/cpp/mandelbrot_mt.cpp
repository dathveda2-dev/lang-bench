#include "common.hpp"
#include <immintrin.h>
#include <omp.h>

namespace {
constexpr uint8_t REV4[16] = {0,8,4,12,2,10,6,14,1,9,5,13,3,11,7,15};

uint32_t run_mandelbrot(int size, int threads, uint8_t *out) noexcept {
    int row_bytes = size >> 3;
    double inv_n = 2.0 / static_cast<double>(size);
    auto *cr_tbl = static_cast<double *>(std::aligned_alloc(64, static_cast<size_t>(size) * sizeof(double)));
    for (int x = 0; x < size; ++x) cr_tbl[x] = static_cast<double>(x) * inv_n - 1.5;

    omp_set_num_threads(threads);
    const __m256d vfour = _mm256_set1_pd(4.0);
    const __m256d vtwo = _mm256_set1_pd(2.0);

    #pragma omp parallel for schedule(dynamic, 16)
    for (int y = 0; y < size; ++y) {
        __m256d ci = _mm256_set1_pd(static_cast<double>(y) * inv_n - 1.0);
        uint8_t *row = out + static_cast<size_t>(y) * row_bytes;
        for (int xb = 0; xb < row_bytes; ++xb) {
            int x = xb << 3;
            __m256d cr0 = _mm256_load_pd(cr_tbl + x), cr1 = _mm256_load_pd(cr_tbl + x + 4);
            __m256d zr0 = cr0, zi0 = ci, zr1 = cr1, zi1 = ci;
            __m256d tr0 = _mm256_mul_pd(zr0, zr0), ti0 = _mm256_mul_pd(zi0, zi0);
            __m256d tr1 = _mm256_mul_pd(zr1, zr1), ti1 = _mm256_mul_pd(zi1, zi1);

            for (int iter = 0; iter < 49; ++iter) {
                if ((iter & 3) == 3) {
                    int m0 = _mm256_movemask_pd(_mm256_cmp_pd(_mm256_add_pd(tr0, ti0), vfour, _CMP_LE_OQ));
                    int m1 = _mm256_movemask_pd(_mm256_cmp_pd(_mm256_add_pd(tr1, ti1), vfour, _CMP_LE_OQ));
                    if ((m0 | m1) == 0) break;
                }
                zi0 = _mm256_fmadd_pd(_mm256_mul_pd(vtwo, zr0), zi0, ci);
                zr0 = _mm256_add_pd(_mm256_sub_pd(tr0, ti0), cr0);
                tr0 = _mm256_mul_pd(zr0, zr0); ti0 = _mm256_mul_pd(zi0, zi0);

                zi1 = _mm256_fmadd_pd(_mm256_mul_pd(vtwo, zr1), zi1, ci);
                zr1 = _mm256_add_pd(_mm256_sub_pd(tr1, ti1), cr1);
                tr1 = _mm256_mul_pd(zr1, zr1); ti1 = _mm256_mul_pd(zi1, zi1);
            }
            int m0 = _mm256_movemask_pd(_mm256_cmp_pd(_mm256_add_pd(tr0, ti0), vfour, _CMP_LE_OQ));
            int m1 = _mm256_movemask_pd(_mm256_cmp_pd(_mm256_add_pd(tr1, ti1), vfour, _CMP_LE_OQ));
            row[xb] = static_cast<uint8_t>((REV4[m0] << 4) | REV4[m1]);
        }
    }
    std::free(cr_tbl);
    size_t total = static_cast<size_t>(size) * row_bytes;
    uint32_t h = 0x811c9dc5u;
    for (size_t i = 0; i < total; ++i) { h ^= out[i]; h *= 0x01000193u; }
    return h;
}
} // namespace

int main(int argc, char **argv) {
    int warmup = 1, iters = 5, size = 16000, threads = 16;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--size") == 0 && i + 1 < argc) size = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = std::atoi(argv[++i]);
    }
    auto *buf = static_cast<uint8_t *>(std::aligned_alloc(64, static_cast<size_t>(size) * (size >> 3)));
    std::vector<uint64_t> w_ns(warmup), i_ns(iters);
    uint32_t h = 0;
    for (int w = 0; w < warmup; ++w) {
        uint64_t t0 = bench_now_ns();
        h = run_mandelbrot(size, threads, buf);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; ++it) {
        uint64_t t0 = bench_now_ns();
        h = run_mandelbrot(size, threads, buf);
        i_ns[it] = bench_now_ns() - t0;
    }
    char chk[32];
    std::snprintf(chk, sizeof(chk), "%08x", h);
    bench_print_timings(chk, w_ns, i_ns);
    std::free(buf);
    return 0;
}
