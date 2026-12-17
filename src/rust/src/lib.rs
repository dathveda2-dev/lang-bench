use std::time::Instant;

#[inline(always)]
pub fn splitmix32(state: &mut u32) -> u32 {
    *state = state.wrapping_add(0x9e37_79b9);
    let mut z = *state;
    z = (z ^ (z >> 16)).wrapping_mul(0x85eb_ca6b);
    z = (z ^ (z >> 13)).wrapping_mul(0xc2b2_ae35);
    z ^ (z >> 16)
}

#[inline(always)]
pub fn now_instant() -> Instant {
    Instant::now()
}

pub fn print_timings(checksum: &str, warmup_ns: &[u128], iter_ns: &[u128]) {
    println!("CHECKSUM={checksum}");
    print!("WARMUP_NS=");
    for (i, v) in warmup_ns.iter().enumerate() {
        if i > 0 {
            print!(",");
        }
        print!("{v}");
    }
    println!();
    print!("ITER_NS=");
    for (i, v) in iter_ns.iter().enumerate() {
        if i > 0 {
            print!(",");
        }
        print!("{v}");
    }
    println!();
}
