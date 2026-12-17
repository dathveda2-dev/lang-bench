#include "common.hpp"
#include <algorithm>
#include <cmath>
#include <immintrin.h>
#include <omp.h>

namespace {
constexpr int MC = 64, KC = 256, NC = 256, MR = 4, NR = 8;

inline void microkernel_4x8(int kc,
                            const double *__restrict__ A, int lda,
                            const double *__restrict__ Bpack,
                            double *__restrict__ C, int ldc) noexcept {
    __m256d c00 = _mm256_loadu_pd(C + 0 * ldc + 0), c01 = _mm256_loadu_pd(C + 0 * ldc + 4);
    __m256d c10 = _mm256_loadu_pd(C + 1 * ldc + 0), c11 = _mm256_loadu_pd(C + 1 * ldc + 4);
    __m256d c20 = _mm256_loadu_pd(C + 2 * ldc + 0), c21 = _mm256_loadu_pd(C + 2 * ldc + 4);
    __m256d c30 = _mm256_loadu_pd(C + 3 * ldc + 0), c31 = _mm256_loadu_pd(C + 3 * ldc + 4);
    const double *a0 = A, *a1 = A + lda, *a2 = A + 2 * lda, *a3 = A + 3 * lda;

    for (int p = 0; p < kc; ++p) {
        __m256d b0 = _mm256_load_pd(Bpack + p * 8 + 0);
        __m256d b1 = _mm256_load_pd(Bpack + p * 8 + 4);
        __m256d va;
        va = _mm256_broadcast_sd(a0 + p); c00 = _mm256_fmadd_pd(va, b0, c00); c01 = _mm256_fmadd_pd(va, b1, c01);
        va = _mm256_broadcast_sd(a1 + p); c10 = _mm256_fmadd_pd(va, b0, c10); c11 = _mm256_fmadd_pd(va, b1, c11);
        va = _mm256_broadcast_sd(a2 + p); c20 = _mm256_fmadd_pd(va, b0, c20); c21 = _mm256_fmadd_pd(va, b1, c21);
        va = _mm256_broadcast_sd(a3 + p); c30 = _mm256_fmadd_pd(va, b0, c30); c31 = _mm256_fmadd_pd(va, b1, c31);
    }
    _mm256_storeu_pd(C + 0 * ldc + 0, c00); _mm256_storeu_pd(C + 0 * ldc + 4, c01);
    _mm256_storeu_pd(C + 1 * ldc + 0, c10); _mm256_storeu_pd(C + 1 * ldc + 4, c11);
    _mm256_storeu_pd(C + 2 * ldc + 0, c20); _mm256_storeu_pd(C + 2 * ldc + 4, c21);
    _mm256_storeu_pd(C + 3 * ldc + 0, c30); _mm256_storeu_pd(C + 3 * ldc + 4, c31);
}

void matmul_avx2(int n, const double *__restrict__ A, const double *__restrict__ B, double *__restrict__ C, int threads) noexcept {
    std::memset(C, 0, static_cast<size_t>(n) * n * sizeof(double));
    omp_set_num_threads(threads);

    #pragma omp parallel
    {
        auto *Bpack = static_cast<double *>(std::aligned_alloc(64, static_cast<size_t>(KC) * NC * sizeof(double)));
        for (int jc = 0; jc < n; jc += NC) {
            int nc = std::min(NC, n - jc);
            int nstrips = (nc + NR - 1) / NR;
            for (int pc = 0; pc < n; pc += KC) {
                int kc = std::min(KC, n - pc);
                for (int s = 0; s < nstrips; ++s) {
                    int j0 = jc + s * NR;
                    int w = std::min(NR, jc + nc - j0);
                    double *dst = Bpack + static_cast<size_t>(s) * kc * NR;
                    for (int p = 0; p < kc; ++p) {
                        const double *src = B + static_cast<size_t>(pc + p) * n + j0;
                        if (w == NR) std::memcpy(dst + p * NR, src, NR * sizeof(double));
                        else {
                            for (int jj = 0; jj < w; ++jj) dst[p * NR + jj] = src[jj];
                            for (int jj = w; jj < NR; ++jj) dst[p * NR + jj] = 0.0;
                        }
                    }
                }
                #pragma omp for schedule(static) nowait
                for (int ic = 0; ic < n; ic += MC) {
                    int mc = std::min(MC, n - ic);
                    for (int s = 0; s < nstrips; ++s) {
                        int j0 = jc + s * NR;
                        int w = std::min(NR, jc + nc - j0);
                        const double *bp = Bpack + static_cast<size_t>(s) * kc * NR;
                        int i = 0;
                        if (w == NR) {
                            for (; i + MR <= mc; i += MR) {
                                microkernel_4x8(kc, A + static_cast<size_t>(ic + i) * n + pc, n,
                                                bp, C + static_cast<size_t>(ic + i) * n + j0, n);
                            }
                        }
                        for (; i < mc; ++i) {
                            double *crow = C + static_cast<size_t>(ic + i) * n + j0;
                            const double *arow = A + static_cast<size_t>(ic + i) * n + pc;
                            for (int p = 0; p < kc; ++p) {
                                double a = arow[p];
                                for (int jj = 0; jj < w; ++jj) crow[jj] += a * bp[p * NR + jj];
                            }
                        }
                    }
                }
                #pragma omp barrier
            }
        }
        std::free(Bpack);
    }
}
} // namespace

int main(int argc, char **argv) {
    int warmup = 1, iters = 5, n = 2048, seed = 42, threads = 16;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--size") == 0 && i + 1 < argc) n = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--seed") == 0 && i + 1 < argc) seed = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = std::atoi(argv[++i]);
    }
    size_t elems = static_cast<size_t>(n) * n;
    auto *A = static_cast<double *>(std::aligned_alloc(64, elems * sizeof(double)));
    auto *B = static_cast<double *>(std::aligned_alloc(64, elems * sizeof(double)));
    auto *C = static_cast<double *>(std::aligned_alloc(64, elems * sizeof(double)));
    for (int i = 0; i < n; ++i)
        for (int j = 0; j < n; ++j) {
            A[static_cast<size_t>(i) * n + j] = static_cast<double>(((i * 131 + j * 17 + seed) & 1023) - 512) * (1.0 / 512.0);
            B[static_cast<size_t>(i) * n + j] = static_cast<double>(((i * 37 + j * 197 + seed) & 1023) - 512) * (1.0 / 512.0);
        }

    std::vector<uint64_t> w_ns(warmup), i_ns(iters);
    for (int w = 0; w < warmup; ++w) {
        uint64_t t0 = bench_now_ns();
        matmul_avx2(n, A, B, C, threads);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; ++it) {
        uint64_t t0 = bench_now_ns();
        matmul_avx2(n, A, B, C, threads);
        i_ns[it] = bench_now_ns() - t0;
    }
    double trace = 0.0, sq = 0.0;
    for (int i = 0; i < n; ++i) trace += C[static_cast<size_t>(i) * n + i];
    for (size_t k = 0; k < elems; ++k) sq += C[k] * C[k];
    char chk[128];
    std::snprintf(chk, sizeof(chk), "%.6f %.6f", trace, std::sqrt(sq));
    bench_print_timings(chk, w_ns, i_ns);
    std::free(A); std::free(B); std::free(C);
    return 0;
}
