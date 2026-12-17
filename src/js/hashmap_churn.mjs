import { nowNs, parseFlags, printTimings, splitmix32 } from './common.mjs';

const STR_POOL_N = 262144;

function runChurn(ops, seed, pool) {
  const half = Math.floor(ops / 2);
  const box = { s: seed >>> 0 };
  let acc = 0;

  const umap = new Map();
  for (let i = 0; i < half; i++) {
    const r = splitmix32(box);
    const idx = r & 0x7ffff;
    const key = idx * 1048576 + (idx ^ 0x5a5a5);
    const act = (r >>> 30) & 3;
    if (act < 2) {
      umap.set(key, r);
    } else if (act === 2) {
      const v = umap.get(key);
      if (v !== undefined) acc = (acc + v) >>> 0;
    } else {
      umap.delete(key);
    }
  }
  for (const v of umap.values()) acc = (acc + v) >>> 0;
  umap.clear();

  const smap = new Map();
  for (let i = 0; i < half; i++) {
    const r = splitmix32(box);
    const idx = r & 0x3ffff;
    const act = (r >>> 30) & 3;
    const k = pool[idx];
    if (act < 2) {
      smap.set(k, r);
    } else if (act === 2) {
      const v = smap.get(k);
      if (v !== undefined) acc = (acc + v) >>> 0;
    } else {
      smap.delete(k);
    }
  }
  for (const v of smap.values()) acc = (acc + v) >>> 0;
  return acc >>> 0;
}

const cfg = parseFlags({ warmup: 2, iters: 5, ops: 10000000, seed: 42 });
const pbox = { s: (cfg.seed ^ 0xcafebabe) >>> 0 };
const pool = new Array(STR_POOL_N);
for (let i = 0; i < STR_POOL_N; i++) {
  const r = splitmix32(pbox);
  pool[i] = 'k_' + r.toString(16).padStart(8, '0') + '_' + (i & 0xff).toString(16);
}

const wNs = [], iNs = [];
let acc = 0;
for (let w = 0; w < cfg.warmup; w++) {
  const t0 = nowNs();
  acc = runChurn(cfg.ops, cfg.seed, pool);
  wNs.push(nowNs() - t0);
}
for (let it = 0; it < cfg.iters; it++) {
  const t0 = nowNs();
  acc = runChurn(cfg.ops, cfg.seed, pool);
  iNs.push(nowNs() - t0);
}
printTimings(acc.toString(16).padStart(8, '0'), wNs, iNs);
