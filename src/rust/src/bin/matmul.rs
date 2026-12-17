use lang_bench_rust::{now_instant, print_timings};
use rayon::prelude::*;
use std::arch::x86_64::*;

const MC: usize = 64;
const KC: usize = 256;
const NC: usize = 256;
const MR: usize = 4;
const NR: usize = 8;

#[target_feature(enable = "avx2,fma")]
unsafe fn microkernel_4x8(kc: usize, a: *const f64, lda: usize, bpack: *const f64, c: *mut f64, ldc: usize) {
    unsafe {
        let mut c00 = _mm256_loadu_pd(c.add(0 * ldc));
        let mut c01 = _mm256_loadu_pd(c.add(0 * ldc + 4));
        let mut c10 = _mm256_loadu_pd(c.add(1 * ldc));
        let mut c11 = _mm256_loadu_pd(c.add(1 * ldc + 4));
        let mut c20 = _mm256_loadu_pd(c.add(2 * ldc));
        let mut c21 = _mm256_loadu_pd(c.add(2 * ldc + 4));
        let mut c30 = _mm256_loadu_pd(c.add(3 * ldc));
        let mut c31 = _mm256_loadu_pd(c.add(3 * ldc + 4));

        let a0 = a;
        let a1 = a.add(lda);
        let a2 = a.add(2 * lda);
        let a3 = a.add(3 * lda);

        for p in 0..kc {
            let b0 = _mm256_loadu_pd(bpack.add(p * 8));
            let b1 = _mm256_loadu_pd(bpack.add(p * 8 + 4));

            let va = _mm256_broadcast_sd(&*a0.add(p));
            c00 = _mm256_fmadd_pd(va, b0, c00);
            c01 = _mm256_fmadd_pd(va, b1, c01);

            let va = _mm256_broadcast_sd(&*a1.add(p));
            c10 = _mm256_fmadd_pd(va, b0, c10);
            c11 = _mm256_fmadd_pd(va, b1, c11);

            let va = _mm256_broadcast_sd(&*a2.add(p));
            c20 = _mm256_fmadd_pd(va, b0, c20);
            c21 = _mm256_fmadd_pd(va, b1, c21);

            let va = _mm256_broadcast_sd(&*a3.add(p));
            c30 = _mm256_fmadd_pd(va, b0, c30);
            c31 = _mm256_fmadd_pd(va, b1, c31);
        }

        _mm256_storeu_pd(c.add(0 * ldc), c00);
        _mm256_storeu_pd(c.add(0 * ldc + 4), c01);
        _mm256_storeu_pd(c.add(1 * ldc), c10);
        _mm256_storeu_pd(c.add(1 * ldc + 4), c11);
        _mm256_storeu_pd(c.add(2 * ldc), c20);
        _mm256_storeu_pd(c.add(2 * ldc + 4), c21);
        _mm256_storeu_pd(c.add(3 * ldc), c30);
        _mm256_storeu_pd(c.add(3 * ldc + 4), c31);
    }
}

fn matmul_avx2(n: usize, a: &[f64], b: &[f64], c: &mut [f64], pool: &rayon::ThreadPool) {
    c.fill(0.0);
    pool.install(|| {
        let mut bpack = vec![0.0f64; KC * NC];
        for jc in (0..n).step_by(NC) {
            let nc = NC.min(n - jc);
            let nstrips = (nc + NR - 1) / NR;
            for pc in (0..n).step_by(KC) {
                let kc = KC.min(n - pc);
                for s in 0..nstrips {
                    let j0 = jc + s * NR;
                    let w = NR.min(jc + nc - j0);
                    let dst_base = s * kc * NR;
                    for p in 0..kc {
                        let src_base = (pc + p) * n + j0;
                        let dst = &mut bpack[dst_base + p * NR..dst_base + (p + 1) * NR];
                        dst[..w].copy_from_slice(&b[src_base..src_base + w]);
                        if w < NR { dst[w..NR].fill(0.0); }
                    }
                }
                let bp_ref = &bpack[..nstrips * kc * NR];
                c.par_chunks_mut(MC * n).enumerate().for_each(|(tile_idx, c_chunk)| {
                    let ic = tile_idx * MC;
                    let mc = MC.min(n - ic);
                    for s in 0..nstrips {
                        let j0 = jc + s * NR;
                        let w = NR.min(jc + nc - j0);
                        let bp = unsafe { bp_ref.as_ptr().add(s * kc * NR) };
                        let mut i = 0;
                        if w == NR {
                            while i + MR <= mc {
                                unsafe {
                                    microkernel_4x8(
                                        kc,
                                        a.as_ptr().add((ic + i) * n + pc),
                                        n,
                                        bp,
                                        c_chunk.as_mut_ptr().add(i * n + j0),
                                        n,
                                    );
                                }
                                i += MR;
                            }
                        }
                        while i < mc {
                            let crow = &mut c_chunk[i * n + j0..i * n + j0 + w];
                            let arow = &a[(ic + i) * n + pc..(ic + i) * n + pc + kc];
                            for p in 0..kc {
                                let av = arow[p];
                                let bslice = &bp_ref[s * kc * NR + p * NR..s * kc * NR + p * NR + w];
                                for jj in 0..w { crow[jj] += av * bslice[jj]; }
                            }
                            i += 1;
                        }
                    }
                });
            }
        }
    });
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters, mut n, mut seed, mut threads) = (1usize, 5usize, 2048usize, 42i32, 16usize);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--size" => { n = args[i + 1].parse().unwrap(); i += 2; }
            "--seed" => { seed = args[i + 1].parse().unwrap(); i += 2; }
            "--threads" => { threads = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }
    let pool = rayon::ThreadPoolBuilder::new().num_threads(threads).build().unwrap();
    let elems = n * n;
    let mut a = vec![0.0f64; elems];
    let mut b = vec![0.0f64; elems];
    let mut c = vec![0.0f64; elems];
    for row in 0..n {
        for col in 0..n {
            let ri = row as i32;
            let ci = col as i32;
            a[row * n + col] = (((ri * 131 + ci * 17 + seed) & 1023) - 512) as f64 * (1.0 / 512.0);
            b[row * n + col] = (((ri * 37 + ci * 197 + seed) & 1023) - 512) as f64 * (1.0 / 512.0);
        }
    }
    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    for _ in 0..warmup {
        let t0 = now_instant();
        matmul_avx2(n, &a, &b, &mut c, &pool);
        w_ns.push(t0.elapsed().as_nanos());
    }
    for _ in 0..iters {
        let t0 = now_instant();
        matmul_avx2(n, &a, &b, &mut c, &pool);
        i_ns.push(t0.elapsed().as_nanos());
    }
    let mut trace = 0.0f64;
    for k in 0..n { trace += c[k * n + k]; }
    let sq: f64 = c.iter().map(|&v| v * v).sum();
    print_timings(&format!("{trace:.6} {:.6}", sq.sqrt()), &w_ns, &i_ns);
}
