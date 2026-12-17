// Zero-import cold-start benchmark for minimal Node/Deno startup overhead.
const raw = typeof globalThis.Deno !== 'undefined' ? Deno.args[0] : process.argv[2];
const seed = (raw !== undefined ? Number(raw) : 42) >>> 0;
let h = 0x811c9dc5;
for (let i = 0; i < 10000; i++) {
  const b = ((Math.imul(seed, 31) + Math.imul(i, 17)) ^ (i >>> 3)) & 0xff;
  h = Math.imul(h ^ b, 0x01000193);
}
console.log('CHECKSUM=' + (h >>> 0).toString(16).padStart(8, '0'));
