use lang_bench_rust::{now_instant, print_timings, splitmix32};
use rustc_hash::FxHashMap;

#[global_allocator]
static GLOBAL: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

const STR_POOL_N: usize = 262_144;

fn run_churn(ops: i64, seed: u32, pool: &[String]) -> u32 {
    let half = ops / 2;
    let mut st = seed;
    let mut acc = 0u32;

    {
        let mut umap: FxHashMap<u64, u32> = FxHashMap::with_capacity_and_hasher(1 << 19, Default::default());
        for _ in 0..half {
            let r = splitmix32(&mut st);
            let idx = r & 0x7_FFFF;
            let key = ((idx as u64) << 20) | ((idx ^ 0x5A5A5) as u64);
            let act = (r >> 30) & 3;
            if act < 2 {
                umap.insert(key, r);
            } else if act == 2 {
                if let Some(&v) = umap.get(&key) {
                    acc = acc.wrapping_add(v);
                }
            } else {
                umap.remove(&key);
            }
        }
        for &v in umap.values() {
            acc = acc.wrapping_add(v);
        }
    }

    {
        let mut smap: FxHashMap<&str, u32> = FxHashMap::with_capacity_and_hasher(1 << 18, Default::default());
        for _ in 0..half {
            let r = splitmix32(&mut st);
            let idx = (r & 0x3_FFFF) as usize;
            let act = (r >> 30) & 3;
            let k = unsafe { pool.get_unchecked(idx).as_str() };
            if act < 2 {
                smap.insert(k, r);
            } else if act == 2 {
                if let Some(&v) = smap.get(k) {
                    acc = acc.wrapping_add(v);
                }
            } else {
                smap.remove(k);
            }
        }
        for &v in smap.values() {
            acc = acc.wrapping_add(v);
        }
    }
    acc
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters, mut ops, mut seed) = (2usize, 5usize, 10_000_000i64, 42u32);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--ops" => { ops = args[i + 1].parse().unwrap(); i += 2; }
            "--seed" => { seed = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }
    let mut st = seed ^ 0xCAFE_BABE;
    let pool: Vec<String> = (0..STR_POOL_N)
        .map(|idx| {
            let r = splitmix32(&mut st);
            format!("k_{r:08x}_{:x}", idx & 0xFF)
        })
        .collect();

    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    let mut acc = 0u32;
    for _ in 0..warmup {
        let t0 = now_instant();
        acc = run_churn(ops, seed, &pool);
        w_ns.push(t0.elapsed().as_nanos());
    }
    for _ in 0..iters {
        let t0 = now_instant();
        acc = run_churn(ops, seed, &pool);
        i_ns.push(t0.elapsed().as_nanos());
    }
    print_timings(&format!("{acc:08x}"), &w_ns, &i_ns);
}
