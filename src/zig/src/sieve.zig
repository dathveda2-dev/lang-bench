const std = @import("std");
const common = @import("common.zig");

const SEG_BYTES: usize = 32768;
const SEG_BITS: u64 = SEG_BYTES * 8;
const PAT_PERIOD: usize = 3 * 5 * 7 * 11 * 13; // 15015 bytes

const SieveResult = struct {
    count: u64,
    largest: u64,
};

fn runSieve(heap: *common.HeapCache, limit: u64) SieveResult {
    if (limit < 2) return .{ .count = 0, .largest = 0 };
    if (limit == 2) return .{ .count = 1, .largest = 2 };

    const sq: usize = @as(usize, @intFromFloat(@sqrt(@as(f64, @floatFromInt(limit))))) + 1;

    const small_comp = heap.alloc(u8, sq + 2);
    defer heap.free(u8, small_comp);
    @memset(small_comp, 0);

    const max_small = sq / 2 + 16;
    const primes = heap.alloc(u32, max_small);
    defer heap.free(u32, primes);
    const next_idx = heap.alloc(u64, max_small);
    defer heap.free(u64, next_idx);
    var nprimes: usize = 0;

    var i: usize = 3;
    while (i <= sq) : (i += 2) {
        if (small_comp[i] == 0) {
            if (i > 13) {
                primes[nprimes] = @intCast(i);
                const i64_val: u64 = @intCast(i);
                next_idx[nprimes] = (i64_val * i64_val - 3) >> 1;
                nprimes += 1;
            }
            var j: usize = i * i;
            while (j <= sq) : (j += i * 2) {
                small_comp[j] = 1;
            }
        }
    }

    // Build cyclic pre-sieved pattern for primes 3, 5, 7, 11, 13
    const pat = heap.alloc(u8, PAT_PERIOD + SEG_BYTES + 64);
    defer heap.free(u8, pat);
    @memset(pat[0..PAT_PERIOD], 0);

    const pre = [_]u32{ 3, 5, 7, 11, 13 };
    const pat_bits: usize = PAT_PERIOD * 8;
    for (pre) |p| {
        const start: usize = (p - 3) >> 1;
        var idx: usize = start;
        while (idx < pat_bits) : (idx += p) {
            pat[idx >> 3] |= @as(u8, 1) << @as(u3, @truncate(idx));
        }
    }
    var off: usize = PAT_PERIOD;
    while (off < PAT_PERIOD + SEG_BYTES) : (off += PAT_PERIOD) {
        const chunk = @min(PAT_PERIOD + SEG_BYTES - off, PAT_PERIOD);
        @memcpy(pat[off .. off + chunk], pat[0..chunk]);
    }

    var seg: [SEG_BYTES]u8 align(64) = undefined;
    const seg_ptr: [*]u8 = &seg;
    const max_bit: u64 = (limit - 3) >> 1;
    const total_bits: u64 = max_bit + 1;

    var count: u64 = 1; // prime 2
    var largest: u64 = 2;
    for (pre) |p| {
        if (p <= limit) {
            count += 1;
            largest = p;
        }
    }

    var low: u64 = 0;
    while (low < total_bits) : (low += SEG_BITS) {
        const high = @min(low + SEG_BITS, total_bits);
        const seg_bits: usize = @intCast(high - low);
        const seg_bytes: usize = (seg_bits + 7) >> 3;

        const pat_off: usize = @intCast((low >> 3) % PAT_PERIOD);
        @memcpy(seg[0..seg_bytes], pat[pat_off .. pat_off + seg_bytes]);

        for (0..nprimes) |k| {
            const j = next_idx[k];
            if (j >= high) continue;
            const p: usize = primes[k];
            const p3 = p * 3;
            var loc: usize = @intCast(j - low);
            while (loc + p3 < seg_bits) {
                seg_ptr[loc >> 3] |= @as(u8, 1) << @as(u3, @truncate(loc));
                loc += p;
                seg_ptr[loc >> 3] |= @as(u8, 1) << @as(u3, @truncate(loc));
                loc += p;
                seg_ptr[loc >> 3] |= @as(u8, 1) << @as(u3, @truncate(loc));
                loc += p;
                seg_ptr[loc >> 3] |= @as(u8, 1) << @as(u3, @truncate(loc));
                loc += p;
            }
            while (loc < seg_bits) {
                seg_ptr[loc >> 3] |= @as(u8, 1) << @as(u3, @truncate(loc));
                loc += p;
            }
            next_idx[k] = low + loc;
        }

        const rem: u3 = @truncate(seg_bits);
        if (rem != 0) {
            seg[seg_bytes - 1] |= ~((@as(u8, 1) << rem) - 1);
        }

        const full_words = seg_bytes >> 3;
        const wptr: [*]const u64 = @ptrCast(&seg);
        var seg_primes: u64 = 0;
        for (0..full_words) |w| {
            seg_primes += @popCount(~wptr[w]);
        }
        var b: usize = full_words << 3;
        while (b < seg_bytes) : (b += 1) {
            seg_primes += @popCount(~seg[b]);
        }
        count += seg_primes;

        if (seg_primes > 0) {
            var bi: usize = seg_bytes;
            while (bi > 0) {
                bi -= 1;
                const inv = ~seg[bi];
                if (inv != 0) {
                    const bit: u64 = 7 - @as(u64, @clz(inv));
                    const idx = low + (@as(u64, bi) << 3) + bit;
                    const cand = 2 * idx + 3;
                    if (cand <= limit and cand > largest) largest = cand;
                    break;
                }
            }
        }
    }

    return .{ .count = count, .largest = largest };
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 7;
    var limit: u64 = 1_000_000_000;

    const args = init.args.vector;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = common.argSlice(args[i]);
        if (std.mem.eql(u8, a, "--warmup") and i + 1 < args.len) {
            i += 1;
            warmup = common.parseIntOr(usize, common.argSlice(args[i]), warmup);
        } else if (std.mem.eql(u8, a, "--iters") and i + 1 < args.len) {
            i += 1;
            iters = common.parseIntOr(usize, common.argSlice(args[i]), iters);
        } else if (std.mem.eql(u8, a, "--limit") and i + 1 < args.len) {
            i += 1;
            limit = common.parseIntOr(u64, common.argSlice(args[i]), limit);
        }
    }

    var heap = common.HeapCache{};
    defer heap.deinit();

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var res: SieveResult = .{ .count = 0, .largest = 0 };

    for (0..warmup) |w| {
        const t0 = common.nowNs();
        res = runSieve(&heap, limit);
        w_ns[w] = common.nowNs() - t0;
    }
    for (0..iters) |it| {
        const t0 = common.nowNs();
        res = runSieve(&heap, limit);
        i_ns[it] = common.nowNs() - t0;
    }

    var chk_buf: [64]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d}:{d}", .{ res.count, res.largest }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
