fn main() {
    let seed: u32 = std::env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(42);
    let mut h: u32 = 0x811c_9dc5;
    for i in 0..10_000u32 {
        let b = ((seed.wrapping_mul(31).wrapping_add(i.wrapping_mul(17))) ^ (i >> 3)) & 0xFF;
        h ^= b;
        h = h.wrapping_mul(0x0100_0193);
    }
    println!("CHECKSUM={h:08x}");
}
