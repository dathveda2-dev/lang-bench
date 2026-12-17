import { Worker, isMainThread, parentPort, workerData } from 'node:worker_threads';
import { fileURLToPath } from 'node:url';
import { nowNs, parseFlags, printTimings } from './common.mjs';

function workerTile(n, r0, r1, A, BT, C) {
  const BS = 64;
  for (let i0 = r0; i0 < r1; i0 += BS) {
    const imax = Math.min(i0 + BS, r1);
    for (let j0 = 0; j0 < n; j0 += BS) {
      const jmax = Math.min(j0 + BS, n);
      for (let k0 = 0; k0 < n; k0 += BS) {
        const kmax = Math.min(k0 + BS, n);
        for (let i = i0; i < imax; i++) {
          const ai = i * n;
          const ci = i * n;
          for (let j = j0; j < jmax; j++) {
            const bj = j * n;
            let sum = C[ci + j];
            let k = k0;
            for (; k + 3 < kmax; k += 4) {
              sum += A[ai + k] * BT[bj + k]
                   + A[ai + k + 1] * BT[bj + k + 1]
                   + A[ai + k + 2] * BT[bj + k + 2]
                   + A[ai + k + 3] * BT[bj + k + 3];
            }
            for (; k < kmax; k++) sum += A[ai + k] * BT[bj + k];
            C[ci + j] = sum;
          }
        }
      }
    }
  }
}

if (!isMainThread) {
  const { n, r0, r1, sabA, sabBT, sabC } = workerData;
  const A = new Float64Array(sabA);
  const BT = new Float64Array(sabBT);
  const C = new Float64Array(sabC);
  parentPort.on('message', () => {
    C.fill(0, r0 * n, r1 * n);
    workerTile(n, r0, r1, A, BT, C);
    parentPort.postMessage(1);
  });
} else {
  const cfg = parseFlags({ warmup: 1, iters: 5, size: 2048, seed: 42, threads: 16 });
  const n = cfg.size;
  const elems = n * n;
  const sabA = new SharedArrayBuffer(elems * 8);
  const sabBT = new SharedArrayBuffer(elems * 8);
  const sabC = new SharedArrayBuffer(elems * 8);
  const A = new Float64Array(sabA);
  const BT = new Float64Array(sabBT);
  const C = new Float64Array(sabC);

  for (let i = 0; i < n; i++) {
    for (let j = 0; j < n; j++) {
      A[i * n + j] = (((i * 131 + j * 17 + cfg.seed) & 1023) - 512) * (1.0 / 512.0);
      BT[j * n + i] = (((i * 37 + j * 197 + cfg.seed) & 1023) - 512) * (1.0 / 512.0);
    }
  }

  const selfPath = fileURLToPath(import.meta.url);
  const workers = [];
  const rowsPer = Math.ceil(n / cfg.threads);
  for (let t = 0; t < cfg.threads; t++) {
    const r0 = t * rowsPer;
    const r1 = Math.min(n, r0 + rowsPer);
    if (r0 >= r1) break;
    workers.push(new Worker(selfPath, { workerData: { n, r0, r1, sabA, sabBT, sabC } }));
  }

  const runOnce = () => Promise.all(workers.map((w) => new Promise((res) => {
    w.once('message', res);
    w.postMessage(1);
  })));

  const wNs = [], iNs = [];
  for (let w = 0; w < cfg.warmup; w++) {
    const t0 = nowNs();
    await runOnce();
    wNs.push(nowNs() - t0);
  }
  for (let it = 0; it < cfg.iters; it++) {
    const t0 = nowNs();
    await runOnce();
    iNs.push(nowNs() - t0);
  }
  for (const w of workers) await w.terminate();

  let trace = 0.0, sq = 0.0;
  for (let i = 0; i < n; i++) trace += C[i * n + i];
  for (let k = 0; k < elems; k++) sq += C[k] * C[k];
  printTimings(`${trace.toFixed(6)} ${Math.sqrt(sq).toFixed(6)}`, wNs, iNs);
}
