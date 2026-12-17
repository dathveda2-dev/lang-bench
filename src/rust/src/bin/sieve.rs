use lang_bench_rust::{now_instant, print_timings};

const SEG_BYTES: usize = 32768;
const SEG_BITS: u64 = (SEG_BYTES * 8) as u64;
const PAT_PERIOD: usize = 3 * 5 * 7 * 11 * 13;

fn run_sieve(limit: u64) -> (u64, u64) {
    if limit < 2 { return (0, 0); }
    if limit == 2 { return (1, 2); }

    let sq = (limit as f64).sqrt() as u64 + 1;
    let mut small = vec![0u8; (sq + 2) as usize];
    let mut primes = Vec::with_capacity((sq / 2 + 16) as usize);
    let mut next_idx = Vec::with_capacity((sq / 2 + 16) as usize);

    let mut i = 3u64;
    while i <= sq {
        if small[i as usize] == 0 {
            if i > 13 {
                primes.push(i as u32);
                next_idx.push((i * i - 3) >> 1);
            }
            let mut j = i * i;
            while j <= sq {
                small[j as usize] = 1;
                j += i * 2;
            }
        }
        i += 2;
    }

    let mut pat = vec![0u8; PAT_PERIOD + SEG_BYTES + 64];
    let pre = [3u32, 5, 7, 11, 13];
    let pat_bits = (PAT_PERIOD as u64) * 8;
    for &p in &pre {
        let mut idx = ((p - 3) >> 1) as u64;
        while idx < pat_bits {
            pat[(idx >> 3) as usize] |= 1u8 << (idx & 7);
            idx += p as u64;
        }
    }
    let mut off = PAT_PERIOD;
    while off < PAT_PERIOD + SEG_BYTES {
        let chunk = PAT_PERIOD.min(PAT_PERIOD + SEG_BYTES - off);
        pat.copy_within(0..chunk, off);
        off += PAT_PERIOD;
    }

    let mut seg = [0u8; SEG_BYTES];
    let total_bits = ((limit - 3) >> 1) + 1;
    let mut count = 1u64;
    let mut largest = 2u64;
    for &p in &pre {
        if (p as u64) <= limit {
            count += 1;
            largest = p as u64;
        }
    }

    let mut low = 0u64;
    while low < total_bits {
        let high = (low + SEG_BITS).min(total_bits);
        let seg_bits = high - low;
        let seg_bytes = ((seg_bits + 7) >> 3) as usize;

        let pat_off = ((low >> 3) as usize) % PAT_PERIOD;
        seg[..seg_bytes].copy_from_slice(&pat[pat_off..pat_off + seg_bytes]);

        let seg_ptr = seg.as_mut_ptr();
        for k in 0..primes.len() {
            let j = unsafe { *next_idx.get_unchecked(k) };
            if j >= high { continue; }
            let p = unsafe { *primes.get_unchecked(k) } as u64;
            let mut loc = j - low;
            let lim = seg_bits;
            unsafe {
                while loc + p * 3 < lim {
                    *seg_ptr.add((loc >> 3) as usize) |= 1u8 << (loc & 7); loc += p;
                    *seg_ptr.add((loc >> 3) as usize) |= 1u8 << (loc & 7); loc += p;
                    *seg_ptr.add((loc >> 3) as usize) |= 1u8 << (loc & 7); loc += p;
                    *seg_ptr.add((loc >> 3) as usize) |= 1u8 << (loc & 7); loc += p;
                }
                while loc < lim {
                    *seg_ptr.add((loc >> 3) as usize) |= 1u8 << (loc & 7);
                    loc += p;
                }
                *next_idx.get_unchecked_mut(k) = low + loc;
            }
        }

        let rem = (seg_bits & 7) as u32;
        if rem != 0 {
            seg[seg_bytes - 1] |= !((1u8 << rem) - 1);
        }

        let full_words = seg_bytes >> 3;
        let wptr = seg.as_ptr() as *const u64;
        let mut seg_primes = 0u64;
        for w in 0..full_words {
            let v = unsafe { wptr.add(w).read_unaligned() };
            seg_primes += (!v).count_ones() as u64;
        }
        for &b in &seg[(full_words << 3)..seg_bytes] {
            seg_primes += (!b).count_ones() as u64;
        }
        count += seg_primes;

        if seg_primes > 0 {
            for b in (0..seg_bytes).rev() {
                let inv = !seg[b];
                if inv != 0 {
                    let bit = 7 - inv.leading_zeros() as u64;
                    let cand = 2 * (low + ((b as u64) << 3) + bit) + 3;
                    if cand <= limit && cand > largest { largest = cand; }
                    break;
                }
            }
        }
        low += SEG_BITS;
    }
    (count, largest)
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters, mut limit) = (2usize, 7usize, 1_000_000_000u64);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--limit" => { limit = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }
    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    let mut res = (0, 0);
    for _ in 0..warmup {
        let t0 = now_instant();
        res = run_sieve(limit);
        w_ns.push(t0.elapsed().as_nanos());
    }
    for _ in 0..iters {
        let t0 = now_instant();
        res = run_sieve(limit);
        i_ns.push(t0.elapsed().as_nanos());
    }
    print_timings(&format!("{}:{}", res.0, res.1), &w_ns, &i_ns);
}
