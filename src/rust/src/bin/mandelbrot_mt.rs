use lang_bench_rust::{now_instant, print_timings};
use rayon::prelude::*;
use std::arch::x86_64::*;

const REV4: [u8; 16] = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15];

#[target_feature(enable = "avx2,fma")]
unsafe fn compute_row(y: usize, size: usize, inv_n: f64, cr_tbl: &[f64], row: &mut [u8]) {
    unsafe {
        let vfour = _mm256_set1_pd(4.0);
        let vtwo = _mm256_set1_pd(2.0);
        let ci = _mm256_set1_pd(y as f64 * inv_n - 1.0);
        let row_bytes = size >> 3;

        for xb in 0..row_bytes {
            let x = xb << 3;
            let cr0 = _mm256_loadu_pd(cr_tbl.as_ptr().add(x));
            let cr1 = _mm256_loadu_pd(cr_tbl.as_ptr().add(x + 4));
            let (mut zr0, mut zi0) = (cr0, ci);
            let (mut zr1, mut zi1) = (cr1, ci);
            let mut tr0 = _mm256_mul_pd(zr0, zr0);
            let mut ti0 = _mm256_mul_pd(zi0, zi0);
            let mut tr1 = _mm256_mul_pd(zr1, zr1);
            let mut ti1 = _mm256_mul_pd(zi1, zi1);

            for iter in 0..49 {
                if (iter & 3) == 3 {
                    let m0 = _mm256_movemask_pd(_mm256_cmp_pd::<_CMP_LE_OQ>(_mm256_add_pd(tr0, ti0), vfour));
                    let m1 = _mm256_movemask_pd(_mm256_cmp_pd::<_CMP_LE_OQ>(_mm256_add_pd(tr1, ti1), vfour));
                    if (m0 | m1) == 0 { break; }
                }
                zi0 = _mm256_fmadd_pd(_mm256_mul_pd(vtwo, zr0), zi0, ci);
                zr0 = _mm256_add_pd(_mm256_sub_pd(tr0, ti0), cr0);
                tr0 = _mm256_mul_pd(zr0, zr0);
                ti0 = _mm256_mul_pd(zi0, zi0);

                zi1 = _mm256_fmadd_pd(_mm256_mul_pd(vtwo, zr1), zi1, ci);
                zr1 = _mm256_add_pd(_mm256_sub_pd(tr1, ti1), cr1);
                tr1 = _mm256_mul_pd(zr1, zr1);
                ti1 = _mm256_mul_pd(zi1, zi1);
            }
            let m0 = _mm256_movemask_pd(_mm256_cmp_pd::<_CMP_LE_OQ>(_mm256_add_pd(tr0, ti0), vfour)) as usize;
            let m1 = _mm256_movemask_pd(_mm256_cmp_pd::<_CMP_LE_OQ>(_mm256_add_pd(tr1, ti1), vfour)) as usize;
            *row.get_unchecked_mut(xb) = (REV4[m0] << 4) | REV4[m1];
        }
    }
}

fn run_mandelbrot(size: usize, out: &mut [u8], pool: &rayon::ThreadPool) -> u32 {
    let row_bytes = size >> 3;
    let inv_n = 2.0 / size as f64;
    let cr_tbl: Vec<f64> = (0..size).map(|x| x as f64 * inv_n - 1.5).collect();

    pool.install(|| {
        out.par_chunks_mut(row_bytes)
            .enumerate()
            .for_each(|(y, row)| unsafe {
                compute_row(y, size, inv_n, &cr_tbl, row);
            });
    });

    let mut h = 0x811c_9dc5u32;
    for &b in out.iter() {
        h ^= b as u32;
        h = h.wrapping_mul(0x0100_0193);
    }
    h
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters, mut size, mut threads) = (1usize, 5usize, 16000usize, 16usize);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--size" => { size = args[i + 1].parse().unwrap(); i += 2; }
            "--threads" => { threads = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }
    let pool = rayon::ThreadPoolBuilder::new().num_threads(threads).build().unwrap();
    let mut buf = vec![0u8; size * (size >> 3)];
    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    let mut h = 0u32;
    for _ in 0..warmup {
        let t0 = now_instant();
        h = run_mandelbrot(size, &mut buf, &pool);
        w_ns.push(t0.elapsed().as_nanos());
    }
    for _ in 0..iters {
        let t0 = now_instant();
        h = run_mandelbrot(size, &mut buf, &pool);
        i_ns.push(t0.elapsed().as_nanos());
    }
    print_timings(&format!("{h:08x}"), &w_ns, &i_ns);
}
