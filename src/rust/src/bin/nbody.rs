use lang_bench_rust::{now_instant, print_timings};
use std::arch::x86_64::*;

const NBODIES: usize = 5;
const PI: f64 = 3.141592653589793;
const SOLAR_MASS: f64 = 4.0 * PI * PI;
const DAYS_PER_YEAR: f64 = 365.24;

#[repr(C, align(32))]
struct Bodies {
    x: [f64; 8],
    y: [f64; 8],
    z: [f64; 8],
    vx: [f64; 8],
    vy: [f64; 8],
    vz: [f64; 8],
    mass: [f64; 8],
}

fn init_bodies() -> Bodies {
    let mut b = Bodies {
        x: [0.0; 8],
        y: [0.0; 8],
        z: [0.0; 8],
        vx: [0.0; 8],
        vy: [0.0; 8],
        vz: [0.0; 8],
        mass: [0.0; 8],
    };
    b.mass[0] = SOLAR_MASS;

    b.x[1] = 4.84143144246472090e+00;
    b.y[1] = -1.16032004402742839e+00;
    b.z[1] = -1.03622044471123109e-01;
    b.vx[1] = 1.66007664274403694e-03 * DAYS_PER_YEAR;
    b.vy[1] = 7.69901118419740425e-03 * DAYS_PER_YEAR;
    b.vz[1] = -6.90460016972063023e-05 * DAYS_PER_YEAR;
    b.mass[1] = 9.54791938424326609e-04 * SOLAR_MASS;

    b.x[2] = 8.34336671824457987e+00;
    b.y[2] = 4.12479856412430479e+00;
    b.z[2] = -4.03523417114321381e-01;
    b.vx[2] = -2.76742510726862411e-03 * DAYS_PER_YEAR;
    b.vy[2] = 4.99852801234917238e-03 * DAYS_PER_YEAR;
    b.vz[2] = 2.30417297573763929e-05 * DAYS_PER_YEAR;
    b.mass[2] = 2.85885980666130812e-04 * SOLAR_MASS;

    b.x[3] = 1.28943695621391310e+01;
    b.y[3] = -1.51111514016986312e+01;
    b.z[3] = -2.23307578892655734e-01;
    b.vx[3] = 2.96460137564761618e-03 * DAYS_PER_YEAR;
    b.vy[3] = 2.37847173959480950e-03 * DAYS_PER_YEAR;
    b.vz[3] = -2.96589568540237556e-05 * DAYS_PER_YEAR;
    b.mass[3] = 4.36624404335156298e-05 * SOLAR_MASS;

    b.x[4] = 1.53796971148509165e+01;
    b.y[4] = -2.59193146099879641e+01;
    b.z[4] = 1.79258772950371181e-01;
    b.vx[4] = 2.68067772490389322e-03 * DAYS_PER_YEAR;
    b.vy[4] = 1.62824170038242295e-03 * DAYS_PER_YEAR;
    b.vz[4] = -9.51592254519715870e-05 * DAYS_PER_YEAR;
    b.mass[4] = 5.15138902046611451e-05 * SOLAR_MASS;

    let (mut px, mut py, mut pz) = (0.0, 0.0, 0.0);
    for i in 0..NBODIES {
        px += b.vx[i] * b.mass[i];
        py += b.vy[i] * b.mass[i];
        pz += b.vz[i] * b.mass[i];
    }
    b.vx[0] = -px / SOLAR_MASS;
    b.vy[0] = -py / SOLAR_MASS;
    b.vz[0] = -pz / SOLAR_MASS;
    b
}

fn energy(b: &Bodies) -> f64 {
    let mut e = 0.0;
    for i in 0..NBODIES {
        e += 0.5 * b.mass[i] * (b.vx[i] * b.vx[i] + b.vy[i] * b.vy[i] + b.vz[i] * b.vz[i]);
        for j in (i + 1)..NBODIES {
            let dx = b.x[i] - b.x[j];
            let dy = b.y[i] - b.y[j];
            let dz = b.z[i] - b.z[j];
            e -= (b.mass[i] * b.mass[j]) / (dx * dx + dy * dy + dz * dz).sqrt();
        }
    }
    e
}

#[target_feature(enable = "avx2,fma")]
unsafe fn advance_avx2(b: &mut Bodies, steps: i64) {
    #[repr(C, align(32))]
    struct Aligned12([f64; 12]);

    let mut dx = Aligned12([1.0; 12]);
    let mut dy = Aligned12([1.0; 12]);
    let mut dz = Aligned12([1.0; 12]);
    let mut mag = Aligned12([0.0; 12]);

    let vdt = _mm256_set1_pd(0.01);
    let vhalf = _mm256_set1_pd(0.5);
    let vthree_half = _mm256_set1_pd(1.5);

    let (mut x0, mut y0, mut z0) = (b.x[0], b.y[0], b.z[0]);
    let (mut x1, mut y1, mut z1) = (b.x[1], b.y[1], b.z[1]);
    let (mut x2, mut y2, mut z2) = (b.x[2], b.y[2], b.z[2]);
    let (mut x3, mut y3, mut z3) = (b.x[3], b.y[3], b.z[3]);
    let (mut x4, mut y4, mut z4) = (b.x[4], b.y[4], b.z[4]);

    let (mut vx0, mut vy0, mut vz0) = (b.vx[0], b.vy[0], b.vz[0]);
    let (mut vx1, mut vy1, mut vz1) = (b.vx[1], b.vy[1], b.vz[1]);
    let (mut vx2, mut vy2, mut vz2) = (b.vx[2], b.vy[2], b.vz[2]);
    let (mut vx3, mut vy3, mut vz3) = (b.vx[3], b.vy[3], b.vz[3]);
    let (mut vx4, mut vy4, mut vz4) = (b.vx[4], b.vy[4], b.vz[4]);

    let (m0, m1, m2, m3, m4) = (b.mass[0], b.mass[1], b.mass[2], b.mass[3], b.mass[4]);

    for _ in 0..steps {
        dx.0[0] = x0 - x1; dy.0[0] = y0 - y1; dz.0[0] = z0 - z1;
        dx.0[1] = x0 - x2; dy.0[1] = y0 - y2; dz.0[1] = z0 - z2;
        dx.0[2] = x0 - x3; dy.0[2] = y0 - y3; dz.0[2] = z0 - z3;
        dx.0[3] = x0 - x4; dy.0[3] = y0 - y4; dz.0[3] = z0 - z4;
        dx.0[4] = x1 - x2; dy.0[4] = y1 - y2; dz.0[4] = z1 - z2;
        dx.0[5] = x1 - x3; dy.0[5] = y1 - y3; dz.0[5] = z1 - z3;
        dx.0[6] = x1 - x4; dy.0[6] = y1 - y4; dz.0[6] = z1 - z4;
        dx.0[7] = x2 - x3; dy.0[7] = y2 - y3; dz.0[7] = z2 - z3;
        dx.0[8] = x2 - x4; dy.0[8] = y2 - y4; dz.0[8] = z2 - z4;
        dx.0[9] = x3 - x4; dy.0[9] = y3 - y4; dz.0[9] = z3 - z4;

        for k in (0..12).step_by(4) {
            unsafe {
                let vx = _mm256_load_pd(dx.0.as_ptr().add(k));
                let vy = _mm256_load_pd(dy.0.as_ptr().add(k));
                let vz = _mm256_load_pd(dz.0.as_ptr().add(k));
                let d2 = _mm256_fmadd_pd(vx, vx, _mm256_fmadd_pd(vy, vy, _mm256_mul_pd(vz, vz)));
                let mut r = _mm256_cvtps_pd(_mm_rsqrt_ps(_mm256_cvtpd_ps(d2)));
                let half_d2 = _mm256_mul_pd(vhalf, d2);
                r = _mm256_mul_pd(r, _mm256_fnmadd_pd(half_d2, _mm256_mul_pd(r, r), vthree_half));
                r = _mm256_mul_pd(r, _mm256_fnmadd_pd(half_d2, _mm256_mul_pd(r, r), vthree_half));
                let r3 = _mm256_mul_pd(_mm256_mul_pd(r, r), r);
                _mm256_store_pd(mag.0.as_mut_ptr().add(k), _mm256_mul_pd(vdt, r3));
            }
        }

        let s = mag.0[0]; vx0 -= dx.0[0]*m1*s; vy0 -= dy.0[0]*m1*s; vz0 -= dz.0[0]*m1*s; vx1 += dx.0[0]*m0*s; vy1 += dy.0[0]*m0*s; vz1 += dz.0[0]*m0*s;
        let s = mag.0[1]; vx0 -= dx.0[1]*m2*s; vy0 -= dy.0[1]*m2*s; vz0 -= dz.0[1]*m2*s; vx2 += dx.0[1]*m0*s; vy2 += dy.0[1]*m0*s; vz2 += dz.0[1]*m0*s;
        let s = mag.0[2]; vx0 -= dx.0[2]*m3*s; vy0 -= dy.0[2]*m3*s; vz0 -= dz.0[2]*m3*s; vx3 += dx.0[2]*m0*s; vy3 += dy.0[2]*m0*s; vz3 += dz.0[2]*m0*s;
        let s = mag.0[3]; vx0 -= dx.0[3]*m4*s; vy0 -= dy.0[3]*m4*s; vz0 -= dz.0[3]*m4*s; vx4 += dx.0[3]*m0*s; vy4 += dy.0[3]*m0*s; vz4 += dz.0[3]*m0*s;
        let s = mag.0[4]; vx1 -= dx.0[4]*m2*s; vy1 -= dy.0[4]*m2*s; vz1 -= dz.0[4]*m2*s; vx2 += dx.0[4]*m1*s; vy2 += dy.0[4]*m1*s; vz2 += dz.0[4]*m1*s;
        let s = mag.0[5]; vx1 -= dx.0[5]*m3*s; vy1 -= dy.0[5]*m3*s; vz1 -= dz.0[5]*m3*s; vx3 += dx.0[5]*m1*s; vy3 += dy.0[5]*m1*s; vz3 += dz.0[5]*m1*s;
        let s = mag.0[6]; vx1 -= dx.0[6]*m4*s; vy1 -= dy.0[6]*m4*s; vz1 -= dz.0[6]*m4*s; vx4 += dx.0[6]*m1*s; vy4 += dy.0[6]*m1*s; vz4 += dz.0[6]*m1*s;
        let s = mag.0[7]; vx2 -= dx.0[7]*m3*s; vy2 -= dy.0[7]*m3*s; vz2 -= dz.0[7]*m3*s; vx3 += dx.0[7]*m2*s; vy3 += dy.0[7]*m2*s; vz3 += dz.0[7]*m2*s;
        let s = mag.0[8]; vx2 -= dx.0[8]*m4*s; vy2 -= dy.0[8]*m4*s; vz2 -= dz.0[8]*m4*s; vx4 += dx.0[8]*m2*s; vy4 += dy.0[8]*m2*s; vz4 += dz.0[8]*m2*s;
        let s = mag.0[9]; vx3 -= dx.0[9]*m4*s; vy3 -= dy.0[9]*m4*s; vz3 -= dz.0[9]*m4*s; vx4 += dx.0[9]*m3*s; vy4 += dy.0[9]*m3*s; vz4 += dz.0[9]*m3*s;

        x0 += 0.01 * vx0; y0 += 0.01 * vy0; z0 += 0.01 * vz0;
        x1 += 0.01 * vx1; y1 += 0.01 * vy1; z1 += 0.01 * vz1;
        x2 += 0.01 * vx2; y2 += 0.01 * vy2; z2 += 0.01 * vz2;
        x3 += 0.01 * vx3; y3 += 0.01 * vy3; z3 += 0.01 * vz3;
        x4 += 0.01 * vx4; y4 += 0.01 * vy4; z4 += 0.01 * vz4;
    }

    b.x[0] = x0; b.y[0] = y0; b.z[0] = z0; b.vx[0] = vx0; b.vy[0] = vy0; b.vz[0] = vz0;
    b.x[1] = x1; b.y[1] = y1; b.z[1] = z1; b.vx[1] = vx1; b.vy[1] = vy1; b.vz[1] = vz1;
    b.x[2] = x2; b.y[2] = y2; b.z[2] = z2; b.vx[2] = vx2; b.vy[2] = vy2; b.vz[2] = vz2;
    b.x[3] = x3; b.y[3] = y3; b.z[3] = z3; b.vx[3] = vx3; b.vy[3] = vy3; b.vz[3] = vz3;
    b.x[4] = x4; b.y[4] = y4; b.z[4] = z4; b.vx[4] = vx4; b.vy[4] = vy4; b.vz[4] = vz4;
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters, mut steps) = (2usize, 7usize, 50_000_000i64);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--steps" => { steps = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }
    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    let (mut e0, mut e1) = (0.0, 0.0);

    for _ in 0..warmup {
        let mut b = init_bodies();
        let t0 = now_instant();
        unsafe { advance_avx2(&mut b, steps); }
        w_ns.push(t0.elapsed().as_nanos());
        e1 = energy(&b);
    }
    for _ in 0..iters {
        let mut b = init_bodies();
        e0 = energy(&b);
        let t0 = now_instant();
        unsafe { advance_avx2(&mut b, steps); }
        i_ns.push(t0.elapsed().as_nanos());
        e1 = energy(&b);
    }
    print_timings(&format!("{e0:.9} {e1:.9}"), &w_ns, &i_ns);
}
