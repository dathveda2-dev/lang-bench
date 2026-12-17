import { nowNs, parseFlags, printTimings, readFileText } from './common.mjs';

function parseNdjson(text) {
  let count = 0;
  let sumCents = 0;
  let sumLatency = 0;
  const len = text.length;
  let start = 0;
  while (start < len) {
    let nl = text.indexOf('\n', start);
    if (nl === -1) nl = len;
    if (nl > start) {
      const obj = JSON.parse(text.slice(start, nl));
      if (obj.active === true && obj.region === 'eu-central' && obj.meta.retries <= 2) {
        count++;
        sumCents += Math.round(obj.score * 100);
        sumLatency += obj.meta.latency_ms;
      }
    }
    start = nl + 1;
  }
  return `${count}:${sumCents}:${sumLatency}`;
}

const cfg = parseFlags({ warmup: 2, iters: 5, file: 'data/events_100mb.ndjson' });
const text = await readFileText(cfg.file);
const wNs = [], iNs = [];
let chk = '';
for (let w = 0; w < cfg.warmup; w++) {
  const t0 = nowNs();
  chk = parseNdjson(text);
  wNs.push(nowNs() - t0);
}
for (let it = 0; it < cfg.iters; it++) {
  const t0 = nowNs();
  chk = parseNdjson(text);
  iNs.push(nowNs() - t0);
}
printTimings(chk, wNs, iNs);
