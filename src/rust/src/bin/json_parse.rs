use lang_bench_rust::{now_instant, print_timings};
use std::arch::x86_64::*;

#[global_allocator]
static GLOBAL: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

struct Parser<'a> {
    buf: &'a [u8],
    pos: usize,
}

impl<'a> Parser<'a> {
    #[inline(always)]
    fn skip_ws(&mut self) {
        while self.pos < self.buf.len() {
            let c = unsafe { *self.buf.get_unchecked(self.pos) };
            if c == b' ' || c == b'\t' || c == b'\r' {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    #[target_feature(enable = "avx2")]
    unsafe fn scan_string_avx2(&mut self) -> Option<&'a [u8]> {
        if self.pos >= self.buf.len() || unsafe { *self.buf.get_unchecked(self.pos) } != b'"' {
            return None;
        }
        self.pos += 1;
        let start = self.pos;
        let vq = _mm256_set1_epi8(b'"' as i8);
        let vb = _mm256_set1_epi8(b'\\' as i8);
        let ptr = self.buf.as_ptr();
        let len = self.buf.len();

        while self.pos + 32 <= len {
            unsafe {
                let c = _mm256_loadu_si256(ptr.add(self.pos) as *const __m256i);
                let mq = _mm256_movemask_epi8(_mm256_cmpeq_epi8(c, vq)) as u32;
                let mb = _mm256_movemask_epi8(_mm256_cmpeq_epi8(c, vb)) as u32;
                let m = mq | mb;
                if m == 0 {
                    self.pos += 32;
                    continue;
                }
                self.pos += m.trailing_zeros() as usize;
                if *ptr.add(self.pos) == b'"' {
                    let s = &self.buf[start..self.pos];
                    self.pos += 1;
                    return Some(s);
                }
                self.pos += 2;
            }
        }
        while self.pos < len {
            let c = unsafe { *ptr.add(self.pos) };
            self.pos += 1;
            if c == b'"' {
                return Some(&self.buf[start..self.pos - 1]);
            }
            if c == b'\\' {
                if self.pos >= len { return None; }
                self.pos += 1;
            }
        }
        None
    }

    #[inline(always)]
    fn scan_string(&mut self) -> Option<&'a [u8]> {
        unsafe { self.scan_string_avx2() }
    }

    #[inline(always)]
    fn parse_i64(&mut self) -> Option<i64> {
        let mut neg = false;
        if self.pos < self.buf.len() && self.buf[self.pos] == b'-' {
            neg = true;
            self.pos += 1;
        }
        if self.pos >= self.buf.len() || !self.buf[self.pos].is_ascii_digit() {
            return None;
        }
        let mut v = 0i64;
        while self.pos < self.buf.len() {
            let c = unsafe { *self.buf.get_unchecked(self.pos) };
            if c.is_ascii_digit() {
                v = v * 10 + (c - b'0') as i64;
                self.pos += 1;
            } else {
                break;
            }
        }
        Some(if neg { -v } else { v })
    }

    #[inline(always)]
    fn parse_score_cents(&mut self) -> Option<i64> {
        let mut neg = false;
        if self.pos < self.buf.len() && self.buf[self.pos] == b'-' {
            neg = true;
            self.pos += 1;
        }
        if self.pos >= self.buf.len() || !self.buf[self.pos].is_ascii_digit() {
            return None;
        }
        let mut whole = 0i64;
        while self.pos < self.buf.len() {
            let c = unsafe { *self.buf.get_unchecked(self.pos) };
            if c.is_ascii_digit() {
                whole = whole * 10 + (c - b'0') as i64;
                self.pos += 1;
            } else {
                break;
            }
        }
        let mut frac = 0i64;
        let mut fd = 0;
        if self.pos < self.buf.len() && self.buf[self.pos] == b'.' {
            self.pos += 1;
            while self.pos < self.buf.len() {
                let c = unsafe { *self.buf.get_unchecked(self.pos) };
                if c.is_ascii_digit() {
                    if fd < 2 {
                        frac = frac * 10 + (c - b'0') as i64;
                        fd += 1;
                    }
                    self.pos += 1;
                } else {
                    break;
                }
            }
        }
        while fd < 2 { frac *= 10; fd += 1; }
        let res = whole * 100 + frac;
        Some(if neg { -res } else { res })
    }

    fn skip_value(&mut self) -> bool {
        self.skip_ws();
        if self.pos >= self.buf.len() { return false; }
        match self.buf[self.pos] {
            b'"' => self.scan_string().is_some(),
            b'{' => {
                self.pos += 1;
                self.skip_ws();
                if self.pos < self.buf.len() && self.buf[self.pos] == b'}' { self.pos += 1; return true; }
                loop {
                    if self.scan_string().is_none() { return false; }
                    self.skip_ws();
                    if self.pos >= self.buf.len() || self.buf[self.pos] != b':' { return false; }
                    self.pos += 1;
                    if !self.skip_value() { return false; }
                    self.skip_ws();
                    if self.pos >= self.buf.len() { return false; }
                    match self.buf[self.pos] {
                        b',' => { self.pos += 1; self.skip_ws(); }
                        b'}' => { self.pos += 1; return true; }
                        _ => return false,
                    }
                }
            }
            b'[' => {
                self.pos += 1;
                self.skip_ws();
                if self.pos < self.buf.len() && self.buf[self.pos] == b']' { self.pos += 1; return true; }
                loop {
                    if !self.skip_value() { return false; }
                    self.skip_ws();
                    if self.pos >= self.buf.len() { return false; }
                    match self.buf[self.pos] {
                        b',' => { self.pos += 1; self.skip_ws(); }
                        b']' => { self.pos += 1; return true; }
                        _ => return false,
                    }
                }
            }
            b't' if self.buf[self.pos..].starts_with(b"true") => { self.pos += 4; true }
            b'f' if self.buf[self.pos..].starts_with(b"false") => { self.pos += 5; true }
            b'n' if self.buf[self.pos..].starts_with(b"null") => { self.pos += 4; true }
            b'-' | b'0'..=b'9' => {
                if self.buf[self.pos] == b'-' { self.pos += 1; }
                while self.pos < self.buf.len() && self.buf[self.pos].is_ascii_digit() { self.pos += 1; }
                if self.pos < self.buf.len() && self.buf[self.pos] == b'.' {
                    self.pos += 1;
                    while self.pos < self.buf.len() && self.buf[self.pos].is_ascii_digit() { self.pos += 1; }
                }
                if self.pos < self.buf.len() && (self.buf[self.pos] == b'e' || self.buf[self.pos] == b'E') {
                    self.pos += 1;
                    if self.pos < self.buf.len() && (self.buf[self.pos] == b'+' || self.buf[self.pos] == b'-') { self.pos += 1; }
                    while self.pos < self.buf.len() && self.buf[self.pos].is_ascii_digit() { self.pos += 1; }
                }
                true
            }
            _ => false,
        }
    }
}

fn parse_ndjson(buf: &[u8]) -> (i64, i64, i64) {
    let mut ps = Parser { buf, pos: 0 };
    let (mut count, mut sum_cents, mut sum_lat) = (0i64, 0i64, 0i64);

    while ps.pos < ps.buf.len() {
        while ps.pos < ps.buf.len() && matches!(ps.buf[ps.pos], b'\n' | b'\r' | b' ' | b'\t') {
            ps.pos += 1;
        }
        if ps.pos >= ps.buf.len() { break; }
        assert_eq!(ps.buf[ps.pos], b'{');
        ps.pos += 1;

        let (mut active, mut region_ok) = (false, false);
        let (mut score_cents, mut latency_ms, mut retries) = (0i64, 0i64, 999i64);
        ps.skip_ws();
        while ps.pos < ps.buf.len() && ps.buf[ps.pos] != b'}' {
            let k = ps.scan_string().expect("key");
            ps.skip_ws();
            assert_eq!(ps.buf[ps.pos], b':');
            ps.pos += 1;
            ps.skip_ws();
            match k {
                b"active" => {
                    if ps.buf[ps.pos..].starts_with(b"true") { active = true; ps.pos += 4; }
                    else if ps.buf[ps.pos..].starts_with(b"false") { active = false; ps.pos += 5; }
                    else { panic!("bad active"); }
                }
                b"region" => {
                    let v = ps.scan_string().expect("region");
                    region_ok = v == b"eu-central";
                }
                b"score" => { score_cents = ps.parse_score_cents().expect("score"); }
                b"meta" => {
                    assert_eq!(ps.buf[ps.pos], b'{');
                    ps.pos += 1;
                    ps.skip_ws();
                    while ps.pos < ps.buf.len() && ps.buf[ps.pos] != b'}' {
                        let mk = ps.scan_string().expect("meta key");
                        ps.skip_ws();
                        assert_eq!(ps.buf[ps.pos], b':');
                        ps.pos += 1;
                        ps.skip_ws();
                        match mk {
                            b"latency_ms" => latency_ms = ps.parse_i64().expect("latency"),
                            b"retries" => retries = ps.parse_i64().expect("retries"),
                            _ => assert!(ps.skip_value()),
                        }
                        ps.skip_ws();
                        if ps.buf[ps.pos] == b',' { ps.pos += 1; ps.skip_ws(); }
                    }
                    assert_eq!(ps.buf[ps.pos], b'}');
                    ps.pos += 1;
                }
                _ => assert!(ps.skip_value()),
            }
            ps.skip_ws();
            if ps.buf[ps.pos] == b',' { ps.pos += 1; ps.skip_ws(); }
        }
        assert_eq!(ps.buf[ps.pos], b'}');
        ps.pos += 1;

        if active && region_ok && retries <= 2 {
            count += 1;
            sum_cents += score_cents;
            sum_lat += latency_ms;
        }
    }
    (count, sum_cents, sum_lat)
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters) = (2usize, 5usize);
    let mut file = "data/events_100mb.ndjson".to_string();
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--file" => { file = args[i + 1].clone(); i += 2; }
            _ => i += 1,
        }
    }
    let data = std::fs::read(&file).expect("read ndjson");
    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    let mut agg = (0, 0, 0);
    for _ in 0..warmup {
        let t0 = now_instant();
        agg = parse_ndjson(&data);
        w_ns.push(t0.elapsed().as_nanos());
    }
    for _ in 0..iters {
        let t0 = now_instant();
        agg = parse_ndjson(&data);
        i_ns.push(t0.elapsed().as_nanos());
    }
    print_timings(&format!("{}:{}:{}", agg.0, agg.1, agg.2), &w_ns, &i_ns);
}
