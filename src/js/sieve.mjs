import { nowNs, parseFlags, printTimings } from './common.mjs';

const SEG_BYTES = 32768;
const SEG_BITS = SEG_BYTES * 8;
const PAT_PERIOD = 3 * 5 * 7 * 11 * 13;

function popcount32(x) {
  x = x - ((x >>> 1) & 0x55555555);
  x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
  return Math.imul((x + (x >>> 4)) & 0x0f0f0f0f, 0x01010101) >>> 24;
}

function runSieve(limit) {
  if (limit < 2) return [0, 0];
  if (limit === 2) return [1, 2];

  const sq = Math.floor(Math.sqrt(limit)) + 1;
  const small = new Uint8Array(sq + 2);
  const primesArr = [];
  const nextArr = [];
  for (let i = 3; i <= sq; i += 2) {
    if (small[i] === 0) {
      if (i > 13) {
        primesArr.push(i);
        nextArr.push((i * i - 3) / 2);
      }
      for (let j = i * i; j <= sq; j += i * 2) small[j] = 1;
    }
  }
  const nprimes = primesArr.length;
  const primes = Int32Array.from(primesArr);
  const nextIdx = Float64Array.from(nextArr);

  const pat = new Uint8Array(PAT_PERIOD + SEG_BYTES + 64);
  const pre = [3, 5, 7, 11, 13];
  const patBits = PAT_PERIOD * 8;
  for (let k = 0; k < 5; k++) {
    const p = pre[k];
    for (let idx = (p - 3) >> 1; idx < patBits; idx += p) {
      pat[idx >> 3] |= 1 << (idx & 7);
    }
  }
  for (let off = PAT_PERIOD; off < PAT_PERIOD + SEG_BYTES; off += PAT_PERIOD) {
    const chunk = Math.min(PAT_PERIOD, PAT_PERIOD + SEG_BYTES - off);
    pat.copyWithin(off, 0, chunk);
  }

  const seg = new Uint8Array(SEG_BYTES);
  const seg32 = new Uint32Array(seg.buffer);
  const totalBits = Math.floor((limit - 3) / 2) + 1;
  let count = 1, largest = 2;
  for (let k = 0; k < 5; k++) {
    if (pre[k] <= limit) { count++; largest = pre[k]; }
  }

  for (let low = 0; low < totalBits; low += SEG_BITS) {
    const high = Math.min(low + SEG_BITS, totalBits);
    const segBits = high - low;
    const segBytes = (segBits + 7) >> 3;

    const patOff = Math.floor(low / 8) % PAT_PERIOD;
    seg.set(pat.subarray(patOff, patOff + segBytes), 0);

    for (let k = 0; k < nprimes; k++) {
      const j = nextIdx[k];
      if (j >= high) continue;
      const p = primes[k];
      let loc = (j - low) | 0;
      const lim = segBits | 0;
      while (loc + p * 3 < lim) {
        seg[loc >> 3] |= 1 << (loc & 7); loc = (loc + p) | 0;
        seg[loc >> 3] |= 1 << (loc & 7); loc = (loc + p) | 0;
        seg[loc >> 3] |= 1 << (loc & 7); loc = (loc + p) | 0;
        seg[loc >> 3] |= 1 << (loc & 7); loc = (loc + p) | 0;
      }
      while (loc < lim) {
        seg[loc >> 3] |= 1 << (loc & 7);
        loc = (loc + p) | 0;
      }
      nextIdx[k] = low + loc;
    }

    const rem = segBits & 7;
    if (rem) seg[segBytes - 1] |= (~((1 << rem) - 1)) & 0xff;

    const fullWords = segBytes >> 2;
    let segPrimes = 0;
    for (let w = 0; w < fullWords; w++) segPrimes += popcount32(~seg32[w]);
    for (let b = fullWords << 2; b < segBytes; b++) segPrimes += popcount32((~seg[b]) & 0xff);
    count += segPrimes;

    if (segPrimes > 0) {
      for (let b = segBytes - 1; b >= 0; b--) {
        const inv = (~seg[b]) & 0xff;
        if (inv) {
          const bit = 31 - Math.clz32(inv);
          const cand = 2 * (low + b * 8 + bit) + 3;
          if (cand <= limit && cand > largest) largest = cand;
          break;
        }
      }
    }
  }
  return [count, largest];
}

const cfg = parseFlags({ warmup: 2, iters: 7, limit: 1000000000 });
const wNs = [], iNs = [];
let res = [0, 0];
for (let w = 0; w < cfg.warmup; w++) {
  const t0 = nowNs();
  res = runSieve(cfg.limit);
  wNs.push(nowNs() - t0);
}
for (let it = 0; it < cfg.iters; it++) {
  const t0 = nowNs();
  res = runSieve(cfg.limit);
  iNs.push(nowNs() - t0);
}
printTimings(`${res[0]}:${res[1]}`, wNs, iNs);
