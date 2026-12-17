import { parseFlags } from './common.mjs';

const cfg = parseFlags({ port: 18080, threads: 12 });

const workerCode = `
self.onmessage = (e) => {
  const { port } = e.data;
  Deno.serve({
    hostname: '127.0.0.1',
    port,
    reusePort: true,
    onListen() { self.postMessage('ready'); },
  }, async (req) => {
    const obj = await req.json();
    const out = '{"seq":' + obj.seq + ',"val":' + (obj.val * 2) + ',"ok":true}';
    return new Response(out, {
      status: 200,
      headers: { 'content-type': 'application/json' },
    });
  });
};
`;

const blobUrl = URL.createObjectURL(new Blob([workerCode], { type: 'application/javascript' }));
const workers = [];
const readyPromises = [];

for (let i = 0; i < Math.max(0, cfg.threads - 1); i++) {
  const w = new Worker(blobUrl, { type: 'module' });
  workers.push(w);
  readyPromises.push(new Promise((res) => {
    w.onmessage = () => res(1);
    w.postMessage({ port: cfg.port });
  }));
}

let mainReady;
const mainReadyPromise = new Promise((res) => { mainReady = res; });

Deno.serve({
  hostname: '127.0.0.1',
  port: cfg.port,
  reusePort: true,
  onListen() { mainReady(1); },
}, async (req) => {
  const obj = await req.json();
  const out = `{"seq":${obj.seq},"val":${obj.val * 2},"ok":true}`;
  return new Response(out, {
    status: 200,
    headers: { 'content-type': 'application/json' },
  });
});

await Promise.all([mainReadyPromise, ...readyPromises]);
console.log(`READY ${cfg.port}`);
