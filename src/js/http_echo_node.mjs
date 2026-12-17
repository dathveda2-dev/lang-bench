import cluster from 'node:cluster';
import http from 'node:http';
import { parseFlags } from './common.mjs';

const cfg = parseFlags({ port: 18080, threads: 12 });

if (cluster.isPrimary) {
  let ready = 0;
  for (let i = 0; i < cfg.threads; i++) {
    const w = cluster.fork();
    w.on('message', (msg) => {
      if (msg === 'ready') {
        ready++;
        if (ready === cfg.threads) {
          process.stdout.write(`READY ${cfg.port}\n`);
        }
      }
    });
  }
  const shutdown = () => {
    for (const id in cluster.workers) cluster.workers[id]?.kill('SIGTERM');
    process.exit(0);
  };
  process.on('SIGTERM', shutdown);
  process.on('SIGINT', shutdown);
} else {
  const srv = http.createServer({ keepAliveTimeout: 60000, noDelay: true }, (req, res) => {
    let body = '';
    req.setEncoding('utf8');
    req.on('data', (chunk) => { body += chunk; });
    req.on('end', () => {
      const obj = JSON.parse(body);
      const out = `{"seq":${obj.seq},"val":${obj.val * 2},"ok":true}`;
      res.writeHead(200, {
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(out),
        'Connection': 'keep-alive',
      });
      res.end(out);
    });
  });
  srv.keepAliveTimeout = 60000;
  srv.headersTimeout = 65000;
  srv.listen(cfg.port, '127.0.0.1', 4096, () => {
    process.send?.('ready');
  });
}
