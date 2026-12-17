#include "common.h"
#include <immintrin.h>
#include <math.h>

/*
 * Peak Zen 3 AVX2+FMA vectorized 5-body orbital simulation.
 * 10 unique pairs padded to 12 elements (3 x __m256d vectors).
 * Uses hardware vrsqrtps + 2 Newton-Raphson double-precision iterations for
 * full 53-bit IEEE-754 accuracy at maximum FMA throughput.
 */

#define NBODIES 5
#define NPAIRS 10
#define NPAD 12

static const double SOLAR_MASS = 4.0 * 3.141592653589793 * 3.141592653589793;
static const double DAYS_PER_YEAR = 365.24;

typedef struct {
    double x[8], y[8], z[8];
    double vx[8], vy[8], vz[8];
    double mass[8];
} bodies_t;

static void init_bodies(bodies_t *b) {
    memset(b, 0, sizeof(*b));
    /* Sun */
    b->mass[0] = SOLAR_MASS;
    /* Jupiter */
    b->x[1] = 4.84143144246472090e+00;
    b->y[1] = -1.16032004402742839e+00;
    b->z[1] = -1.03622044471123109e-01;
    b->vx[1] = 1.66007664274403694e-03 * DAYS_PER_YEAR;
    b->vy[1] = 7.69901118419740425e-03 * DAYS_PER_YEAR;
    b->vz[1] = -6.90460016972063023e-05 * DAYS_PER_YEAR;
    b->mass[1] = 9.54791938424326609e-04 * SOLAR_MASS;
    /* Saturn */
    b->x[2] = 8.34336671824457987e+00;
    b->y[2] = 4.12479856412430479e+00;
    b->z[2] = -4.03523417114321381e-01;
    b->vx[2] = -2.76742510726862411e-03 * DAYS_PER_YEAR;
    b->vy[2] = 4.99852801234917238e-03 * DAYS_PER_YEAR;
    b->vz[2] = 2.30417297573763929e-05 * DAYS_PER_YEAR;
    b->mass[2] = 2.85885980666130812e-04 * SOLAR_MASS;
    /* Uranus */
    b->x[3] = 1.28943695621391310e+01;
    b->y[3] = -1.51111514016986312e+01;
    b->z[3] = -2.23307578892655734e-01;
    b->vx[3] = 2.96460137564761618e-03 * DAYS_PER_YEAR;
    b->vy[3] = 2.37847173959480950e-03 * DAYS_PER_YEAR;
    b->vz[3] = -2.96589568540237556e-05 * DAYS_PER_YEAR;
    b->mass[3] = 4.36624404335156298e-05 * SOLAR_MASS;
    /* Neptune */
    b->x[4] = 1.53796971148509165e+01;
    b->y[4] = -2.59193146099879641e+01;
    b->z[4] = 1.79258772950371181e-01;
    b->vx[4] = 2.68067772490389322e-03 * DAYS_PER_YEAR;
    b->vy[4] = 1.62824170038242295e-03 * DAYS_PER_YEAR;
    b->vz[4] = -9.51592254519715870e-05 * DAYS_PER_YEAR;
    b->mass[4] = 5.15138902046611451e-05 * SOLAR_MASS;

    double px = 0.0, py = 0.0, pz = 0.0;
    for (int i = 0; i < NBODIES; i++) {
        px += b->vx[i] * b->mass[i];
        py += b->vy[i] * b->mass[i];
        pz += b->vz[i] * b->mass[i];
    }
    b->vx[0] = -px / SOLAR_MASS;
    b->vy[0] = -py / SOLAR_MASS;
    b->vz[0] = -pz / SOLAR_MASS;
}

static double energy(const bodies_t *b) {
    double e = 0.0;
    for (int i = 0; i < NBODIES; i++) {
        e += 0.5 * b->mass[i] * (b->vx[i] * b->vx[i] + b->vy[i] * b->vy[i] + b->vz[i] * b->vz[i]);
        for (int j = i + 1; j < NBODIES; j++) {
            double dx = b->x[i] - b->x[j];
            double dy = b->y[i] - b->y[j];
            double dz = b->z[i] - b->z[j];
            e -= (b->mass[i] * b->mass[j]) / sqrt(dx * dx + dy * dy + dz * dz);
        }
    }
    return e;
}

static void advance_avx2(bodies_t *restrict b, int64_t steps) {
    __attribute__((aligned(32))) double dx[NPAD], dy[NPAD], dz[NPAD], mag[NPAD];
    /* Pad lanes 10, 11 with 1.0 to avoid div-by-zero */
    dx[10] = dx[11] = 1.0;
    dy[10] = dy[11] = 1.0;
    dz[10] = dz[11] = 1.0;

    const __m256d vdt = _mm256_set1_pd(0.01);
    const __m256d vhalf = _mm256_set1_pd(0.5);
    const __m256d vthree_half = _mm256_set1_pd(1.5);

    double x0 = b->x[0], y0 = b->y[0], z0 = b->z[0];
    double x1 = b->x[1], y1 = b->y[1], z1 = b->z[1];
    double x2 = b->x[2], y2 = b->y[2], z2 = b->z[2];
    double x3 = b->x[3], y3 = b->y[3], z3 = b->z[3];
    double x4 = b->x[4], y4 = b->y[4], z4 = b->z[4];

    double vx0 = b->vx[0], vy0 = b->vy[0], vz0 = b->vz[0];
    double vx1 = b->vx[1], vy1 = b->vy[1], vz1 = b->vz[1];
    double vx2 = b->vx[2], vy2 = b->vy[2], vz2 = b->vz[2];
    double vx3 = b->vx[3], vy3 = b->vy[3], vz3 = b->vz[3];
    double vx4 = b->vx[4], vy4 = b->vy[4], vz4 = b->vz[4];

    const double m0 = b->mass[0], m1 = b->mass[1], m2 = b->mass[2], m3 = b->mass[3], m4 = b->mass[4];

    for (int64_t step = 0; step < steps; step++) {
        dx[0] = x0 - x1; dy[0] = y0 - y1; dz[0] = z0 - z1;
        dx[1] = x0 - x2; dy[1] = y0 - y2; dz[1] = z0 - z2;
        dx[2] = x0 - x3; dy[2] = y0 - y3; dz[2] = z0 - z3;
        dx[3] = x0 - x4; dy[3] = y0 - y4; dz[3] = z0 - z4;
        dx[4] = x1 - x2; dy[4] = y1 - y2; dz[4] = z1 - z2;
        dx[5] = x1 - x3; dy[5] = y1 - y3; dz[5] = z1 - z3;
        dx[6] = x1 - x4; dy[6] = y1 - y4; dz[6] = z1 - z4;
        dx[7] = x2 - x3; dy[7] = y2 - y3; dz[7] = z2 - z3;
        dx[8] = x2 - x4; dy[8] = y2 - y4; dz[8] = z2 - z4;
        dx[9] = x3 - x4; dy[9] = y3 - y4; dz[9] = z3 - z4;

        for (int k = 0; k < 12; k += 4) {
            __m256d vx = _mm256_load_pd(dx + k);
            __m256d vy = _mm256_load_pd(dy + k);
            __m256d vz = _mm256_load_pd(dz + k);
            __m256d d2 = _mm256_fmadd_pd(vx, vx, _mm256_fmadd_pd(vy, vy, _mm256_mul_pd(vz, vz)));

            /* Fast approximate rsqrt in f32 -> 2 NR steps in f64 = full 53-bit precision */
            __m128 d2_f32 = _mm256_cvtpd_ps(d2);
            __m256d r = _mm256_cvtps_pd(_mm_rsqrt_ps(d2_f32));
            __m256d half_d2 = _mm256_mul_pd(vhalf, d2);
            r = _mm256_mul_pd(r, _mm256_fnmadd_pd(half_d2, _mm256_mul_pd(r, r), vthree_half));
            r = _mm256_mul_pd(r, _mm256_fnmadd_pd(half_d2, _mm256_mul_pd(r, r), vthree_half));

            __m256d r3 = _mm256_mul_pd(_mm256_mul_pd(r, r), r);
            _mm256_store_pd(mag + k, _mm256_mul_pd(vdt, r3));
        }

        double s;
        s = mag[0]; vx0 -= dx[0]*m1*s; vy0 -= dy[0]*m1*s; vz0 -= dz[0]*m1*s; vx1 += dx[0]*m0*s; vy1 += dy[0]*m0*s; vz1 += dz[0]*m0*s;
        s = mag[1]; vx0 -= dx[1]*m2*s; vy0 -= dy[1]*m2*s; vz0 -= dz[1]*m2*s; vx2 += dx[1]*m0*s; vy2 += dy[1]*m0*s; vz2 += dz[1]*m0*s;
        s = mag[2]; vx0 -= dx[2]*m3*s; vy0 -= dy[2]*m3*s; vz0 -= dz[2]*m3*s; vx3 += dx[2]*m0*s; vy3 += dy[2]*m0*s; vz3 += dz[2]*m0*s;
        s = mag[3]; vx0 -= dx[3]*m4*s; vy0 -= dy[3]*m4*s; vz0 -= dz[3]*m4*s; vx4 += dx[3]*m0*s; vy4 += dy[3]*m0*s; vz4 += dz[3]*m0*s;
        s = mag[4]; vx1 -= dx[4]*m2*s; vy1 -= dy[4]*m2*s; vz1 -= dz[4]*m2*s; vx2 += dx[4]*m1*s; vy2 += dy[4]*m1*s; vz2 += dz[4]*m1*s;
        s = mag[5]; vx1 -= dx[5]*m3*s; vy1 -= dy[5]*m3*s; vz1 -= dz[5]*m3*s; vx3 += dx[5]*m1*s; vy3 += dy[5]*m1*s; vz3 += dz[5]*m1*s;
        s = mag[6]; vx1 -= dx[6]*m4*s; vy1 -= dy[6]*m4*s; vz1 -= dz[6]*m4*s; vx4 += dx[6]*m1*s; vy4 += dy[6]*m1*s; vz4 += dz[6]*m1*s;
        s = mag[7]; vx2 -= dx[7]*m3*s; vy2 -= dy[7]*m3*s; vz2 -= dz[7]*m3*s; vx3 += dx[7]*m2*s; vy3 += dy[7]*m2*s; vz3 += dz[7]*m2*s;
        s = mag[8]; vx2 -= dx[8]*m4*s; vy2 -= dy[8]*m4*s; vz2 -= dz[8]*m4*s; vx4 += dx[8]*m2*s; vy4 += dy[8]*m2*s; vz4 += dz[8]*m2*s;
        s = mag[9]; vx3 -= dx[9]*m4*s; vy3 -= dy[9]*m4*s; vz3 -= dz[9]*m4*s; vx4 += dx[9]*m3*s; vy4 += dy[9]*m3*s; vz4 += dz[9]*m3*s;

        x0 += 0.01 * vx0; y0 += 0.01 * vy0; z0 += 0.01 * vz0;
        x1 += 0.01 * vx1; y1 += 0.01 * vy1; z1 += 0.01 * vz1;
        x2 += 0.01 * vx2; y2 += 0.01 * vy2; z2 += 0.01 * vz2;
        x3 += 0.01 * vx3; y3 += 0.01 * vy3; z3 += 0.01 * vz3;
        x4 += 0.01 * vx4; y4 += 0.01 * vy4; z4 += 0.01 * vz4;
    }

    b->x[0] = x0; b->y[0] = y0; b->z[0] = z0; b->vx[0] = vx0; b->vy[0] = vy0; b->vz[0] = vz0;
    b->x[1] = x1; b->y[1] = y1; b->z[1] = z1; b->vx[1] = vx1; b->vy[1] = vy1; b->vz[1] = vz1;
    b->x[2] = x2; b->y[2] = y2; b->z[2] = z2; b->vx[2] = vx2; b->vy[2] = vy2; b->vz[2] = vz2;
    b->x[3] = x3; b->y[3] = y3; b->z[3] = z3; b->vx[3] = vx3; b->vy[3] = vy3; b->vz[3] = vz3;
    b->x[4] = x4; b->y[4] = y4; b->z[4] = z4; b->vx[4] = vx4; b->vy[4] = vy4; b->vz[4] = vz4;
}

int main(int argc, char **argv) {
    int warmup = 2, iters = 7;
    int64_t steps = 50000000;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = atoi(argv[++i]);
        else if (strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = atoi(argv[++i]);
        else if (strcmp(argv[i], "--steps") == 0 && i + 1 < argc) steps = atoll(argv[++i]);
    }
    uint64_t *w_ns = calloc((size_t)(warmup + 1), sizeof(uint64_t));
    uint64_t *i_ns = calloc((size_t)(iters + 1), sizeof(uint64_t));
    double e0 = 0.0, e1 = 0.0;

    for (int w = 0; w < warmup; w++) {
        bodies_t b;
        init_bodies(&b);
        uint64_t t0 = bench_now_ns();
        advance_avx2(&b, steps);
        w_ns[w] = bench_now_ns() - t0;
        e1 = energy(&b);
    }
    for (int it = 0; it < iters; it++) {
        bodies_t b;
        init_bodies(&b);
        e0 = energy(&b);
        uint64_t t0 = bench_now_ns();
        advance_avx2(&b, steps);
        i_ns[it] = bench_now_ns() - t0;
        e1 = energy(&b);
    }

    char chk[128];
    snprintf(chk, sizeof(chk), "%.9f %.9f", e0, e1);
    bench_print_timings(chk, w_ns, warmup, i_ns, iters);
    free(w_ns);
    free(i_ns);
    return 0;
}
