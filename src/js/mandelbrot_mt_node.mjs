import { Worker, isMainThread, parentPort, workerData } from 'node:worker_threads';
import { fileURLToPath } from 'node:url';
import { nowNs, parseFlags, printTimings } from './common.mjs';

function computeChunk(size, rowBytes, invN, crTbl, out, counter) {
  for (;;) {
    const y0 = Atomics.add(counter, 0, 16);
    if (y0 >= size) break;
    const y1 = Math.min(y0 + 16, size);
    for (let y = y0; y < y1; y++) {
      const ci = y * invN - 1.0;
      const base = y * rowBytes;
      for (let xb = 0; xb < rowBytes; xb++) {
        let byte = 0;
        const x0 = xb << 3;
        for (let b = 0; b < 8; b++) {
          const cr = crTbl[x0 + b];
          let zr = cr, zi = ci, tr = zr * zr, ti = zi * zi;
          for (let it = 0; it < 49; it++) {
            if (tr + ti > 4.0) break;
            zi = 2.0 * zr * zi + ci;
            zr = tr - ti + cr;
            tr = zr * zr;
            ti = zi * zi;
          }
          byte = (byte << 1) | (tr + ti <= 4.0 ? 1 : 0);
        }
        out[base + xb] = byte;
      }
    }
  }
}

if (!isMainThread) {
  const { size, sabOut, sabCr, sabCnt } = workerData;
  const out = new Uint8Array(sabOut);
  const crTbl = new Float64Array(sabCr);
  const counter = new Int32Array(sabCnt);
  const rowBytes = size >> 3;
  const invN = 2.0 / size;
  parentPort.on('message', () => {
    computeChunk(size, rowBytes, invN, crTbl, out, counter);
    parentPort.postMessage(1);
  });
} else {
  const cfg = parseFlags({ warmup: 1, iters: 5, size: 16000, threads: 16 });
  const size = cfg.size;
  const rowBytes = size >> 3;
  const totalBytes = size * rowBytes;
  const sabOut = new SharedArrayBuffer(totalBytes);
  const sabCr = new SharedArrayBuffer(size * 8);
  const sabCnt = new SharedArrayBuffer(4);
  const out = new Uint8Array(sabOut);
  const crTbl = new Float64Array(sabCr);
  const counter = new Int32Array(sabCnt);
  const invN = 2.0 / size;
  for (let x = 0; x < size; x++) crTbl[x] = x * invN - 1.5;

  const selfPath = fileURLToPath(import.meta.url);
  const workers = [];
  for (let t = 0; t < cfg.threads; t++) {
    workers.push(new Worker(selfPath, { workerData: { size, sabOut, sabCr, sabCnt } }));
  }

  const runOnce = async () => {
    Atomics.store(counter, 0, 0);
    await Promise.all(workers.map((w) => new Promise((res) => {
      w.once('message', res);
      w.postMessage(1);
    })));
    let h = 0x811c9dc5;
    for (let i = 0; i < totalBytes; i++) {
      h = Math.imul(h ^ out[i], 0x01000193);
    }
    return h >>> 0;
  };

  const wNs = [], iNs = [];
  let h = 0;
  for (let w = 0; w < cfg.warmup; w++) {
    const t0 = nowNs();
    h = await runOnce();
    wNs.push(nowNs() - t0);
  }
  for (let it = 0; it < cfg.iters; it++) {
    const t0 = nowNs();
    h = await runOnce();
    iNs.push(nowNs() - t0);
  }
  for (const w of workers) await w.terminate();
  printTimings(h.toString(16).padStart(8, '0'), wNs, iNs);
}
