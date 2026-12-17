// Shared JS/TS utilities compatible with both Node v26 and Deno 2.9.
export const isDeno = typeof globalThis.Deno !== 'undefined';

export function getArgs() {
  return isDeno ? Deno.args : process.argv.slice(2);
}

export function nowNs() {
  if (!isDeno && typeof process !== 'undefined' && process.hrtime?.bigint) {
    return process.hrtime.bigint();
  }
  return BigInt(Math.round(performance.now() * 1e6));
}

export function splitmix32(box) {
  box.s = (box.s + 0x9e3779b9) >>> 0;
  let z = box.s;
  z = Math.imul(z ^ (z >>> 16), 0x85ebca6b) >>> 0;
  z = Math.imul(z ^ (z >>> 13), 0xc2b2ae35) >>> 0;
  return (z ^ (z >>> 16)) >>> 0;
}

export function parseFlags(defaults) {
  const args = getArgs();
  const out = { ...defaults };
  for (let i = 0; i < args.length; i++) {
    if (args[i].startsWith('--') && i + 1 < args.length) {
      const k = args[i].slice(2);
      const v = args[++i];
      out[k] = typeof defaults[k] === 'number' ? Number(v) : v;
    }
  }
  return out;
}

export function printTimings(checksum, warmupNs, iterNs) {
  console.log(`CHECKSUM=${checksum}`);
  console.log(`WARMUP_NS=${warmupNs.map(String).join(',')}`);
  console.log(`ITER_NS=${iterNs.map(String).join(',')}`);
}

export async function readFileText(path) {
  if (isDeno) return await Deno.readTextFile(path);
  const fs = await import('node:fs');
  return fs.readFileSync(path, 'utf8');
}
