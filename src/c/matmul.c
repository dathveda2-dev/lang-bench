#include "common.h"
#include <immintrin.h>
#include <math.h>
#include <omp.h>

/*
 * Peak Zen 3 parallel dense f64 matrix multiplication (C = A * B).
 * - 3-level cache blocking (MC=64, KC=256, NC=256)
 * - Packed B panels (NR=8) for sequential streaming L1 hits
 * - 4x8 AVX2+FMA register-blocked micro-kernel (8 YMM accumulators, 2 B regs, 1 A broadcast)
 * - OpenMP 16-thread parallelism across outer MC tiles
 */

#define MC 64
#define KC 256
#define NC 256
#define MR 4
#define NR 8

static inline void microkernel_4x8(int kc,
                                   const double *restrict A, int lda,
                                   const double *restrict Bpack,
                                   double *restrict C, int ldc) {
    __m256d c00 = _mm256_loadu_pd(C + 0 * ldc + 0);
    __m256d c01 = _mm256_loadu_pd(C + 0 * ldc + 4);
    __m256d c10 = _mm256_loadu_pd(C + 1 * ldc + 0);
    __m256d c11 = _mm256_loadu_pd(C + 1 * ldc + 4);
    __m256d c20 = _mm256_loadu_pd(C + 2 * ldc + 0);
    __m256d c21 = _mm256_loadu_pd(C + 2 * ldc + 4);
    __m256d c30 = _mm256_loadu_pd(C + 3 * ldc + 0);
    __m256d c31 = _mm256_loadu_pd(C + 3 * ldc + 4);

    const double *a0 = A + 0 * lda;
    const double *a1 = A + 1 * lda;
    const double *a2 = A + 2 * lda;
    const double *a3 = A + 3 * lda;

    for (int p = 0; p < kc; p++) {
        __m256d b0 = _mm256_load_pd(Bpack + p * 8 + 0);
        __m256d b1 = _mm256_load_pd(Bpack + p * 8 + 4);

        __m256d va;
        va = _mm256_broadcast_sd(a0 + p);
        c00 = _mm256_fmadd_pd(va, b0, c00);
        c01 = _mm256_fmadd_pd(va, b1, c01);

        va = _mm256_broadcast_sd(a1 + p);
        c10 = _mm256_fmadd_pd(va, b0, c10);
        c11 = _mm256_fmadd_pd(va, b1, c11);

        va = _mm256_broadcast_sd(a2 + p);
        c20 = _mm256_fmadd_pd(va, b0, c20);
        c21 = _mm256_fmadd_pd(va, b1, c21);

        va = _mm256_broadcast_sd(a3 + p);
        c30 = _mm256_fmadd_pd(va, b0, c30);
        c31 = _mm256_fmadd_pd(va, b1, c31);
    }

    _mm256_storeu_pd(C + 0 * ldc + 0, c00);
    _mm256_storeu_pd(C + 0 * ldc + 4, c01);
    _mm256_storeu_pd(C + 1 * ldc + 0, c10);
    _mm256_storeu_pd(C + 1 * ldc + 4, c11);
    _mm256_storeu_pd(C + 2 * ldc + 0, c20);
    _mm256_storeu_pd(C + 2 * ldc + 4, c21);
    _mm256_storeu_pd(C + 3 * ldc + 0, c30);
    _mm256_storeu_pd(C + 3 * ldc + 4, c31);
}

static void matmul_avx2(int n, const double *restrict A, const double *restrict B, double *restrict C, int threads) {
    memset(C, 0, (size_t)n * (size_t)n * sizeof(double));
    omp_set_num_threads(threads);

    #pragma omp parallel
    {
        double *Bpack = aligned_alloc(64, (size_t)KC * (size_t)NC * sizeof(double));

        for (int jc = 0; jc < n; jc += NC) {
            int nc = (jc + NC <= n) ? NC : (n - jc);
            for (int pc = 0; pc < n; pc += KC) {
                int kc = (pc + KC <= n) ? KC : (n - pc);

                /* Pack B[pc:pc+kc, jc:jc+nc] into contiguous 8-column strips */
                int nstrips = (nc + NR - 1) / NR;
                for (int s = 0; s < nstrips; s++) {
                    int j0 = jc + s * NR;
                    int w = (j0 + NR <= jc + nc) ? NR : (jc + nc - j0);
                    double *dst = Bpack + (size_t)s * (size_t)kc * NR;
                    for (int p = 0; p < kc; p++) {
                        const double *src = B + (size_t)(pc + p) * (size_t)n + j0;
                        if (w == NR) {
                            memcpy(dst + p * NR, src, NR * sizeof(double));
                        } else {
                            for (int jj = 0; jj < w; jj++) dst[p * NR + jj] = src[jj];
                            for (int jj = w; jj < NR; jj++) dst[p * NR + jj] = 0.0;
                        }
                    }
                }

                #pragma omp for schedule(static) nowait
                for (int ic = 0; ic < n; ic += MC) {
                    int mc = (ic + MC <= n) ? MC : (n - ic);
                    for (int s = 0; s < nstrips; s++) {
                        int j0 = jc + s * NR;
                        int w = (j0 + NR <= jc + nc) ? NR : (jc + nc - j0);
                        const double *bp = Bpack + (size_t)s * (size_t)kc * NR;
                        int i = 0;
                        if (w == NR) {
                            for (; i + MR <= mc; i += MR) {
                                microkernel_4x8(kc,
                                                A + (size_t)(ic + i) * (size_t)n + pc, n,
                                                bp,
                                                C + (size_t)(ic + i) * (size_t)n + j0, n);
                            }
                        }
                        for (; i < mc; i++) {
                            double *crow = C + (size_t)(ic + i) * (size_t)n + j0;
                            const double *arow = A + (size_t)(ic + i) * (size_t)n + pc;
                            for (int p = 0; p < kc; p++) {
                                double a = arow[p];
                                for (int jj = 0; jj < w; jj++) crow[jj] += a * bp[p * NR + jj];
                            }
                        }
                    }
                }
                #pragma omp barrier
            }
        }
        free(Bpack);
    }
}

int main(int argc, char **argv) {
    int warmup = 1, iters = 5, n = 2048, seed = 42, threads = 16;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = atoi(argv[++i]);
        else if (strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = atoi(argv[++i]);
        else if (strcmp(argv[i], "--size") == 0 && i + 1 < argc) n = atoi(argv[++i]);
        else if (strcmp(argv[i], "--seed") == 0 && i + 1 < argc) seed = atoi(argv[++i]);
        else if (strcmp(argv[i], "--threads") == 0 && i + 1 < argc) threads = atoi(argv[++i]);
    }

    size_t elems = (size_t)n * (size_t)n;
    double *A = aligned_alloc(64, elems * sizeof(double));
    double *B = aligned_alloc(64, elems * sizeof(double));
    double *C = aligned_alloc(64, elems * sizeof(double));

    for (int i = 0; i < n; i++) {
        for (int j = 0; j < n; j++) {
            A[(size_t)i * n + j] = (double)((int)((i * 131 + j * 17 + seed) & 1023) - 512) * (1.0 / 512.0);
            B[(size_t)i * n + j] = (double)((int)((i * 37 + j * 197 + seed) & 1023) - 512) * (1.0 / 512.0);
        }
    }

    uint64_t *w_ns = calloc((size_t)(warmup + 1), sizeof(uint64_t));
    uint64_t *i_ns = calloc((size_t)(iters + 1), sizeof(uint64_t));

    for (int w = 0; w < warmup; w++) {
        uint64_t t0 = bench_now_ns();
        matmul_avx2(n, A, B, C, threads);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; it++) {
        uint64_t t0 = bench_now_ns();
        matmul_avx2(n, A, B, C, threads);
        i_ns[it] = bench_now_ns() - t0;
    }

    double trace = 0.0, sq = 0.0;
    for (int i = 0; i < n; i++) trace += C[(size_t)i * n + i];
    for (size_t k = 0; k < elems; k++) sq += C[k] * C[k];

    char chk[128];
    snprintf(chk, sizeof(chk), "%.6f %.6f", trace, sqrt(sq));
    bench_print_timings(chk, w_ns, warmup, i_ns, iters);

    free(A); free(B); free(C);
    free(w_ns); free(i_ns);
    return 0;
}
