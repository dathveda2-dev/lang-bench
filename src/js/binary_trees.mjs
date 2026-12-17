import { nowNs, parseFlags, printTimings } from './common.mjs';

class Node {
  constructor(left, right) {
    this.left = left;
    this.right = right;
  }
}

function makeTree(depth) {
  if (depth > 0) return new Node(makeTree(depth - 1), makeTree(depth - 1));
  return new Node(null, null);
}

function checkTree(n) {
  if (n.left === null) return 1;
  return 1 + checkTree(n.left) + checkTree(n.right);
}

function runBinaryTrees(maxDepth) {
  const minDepth = 4;
  if (maxDepth < minDepth + 2) maxDepth = minDepth + 2;
  const stretchDepth = maxDepth + 1;

  let total = checkTree(makeTree(stretchDepth));
  const longLived = makeTree(maxDepth);

  for (let depth = minDepth; depth <= maxDepth; depth += 2) {
    const iterations = 1 << (maxDepth - depth + minDepth);
    let sum = 0;
    for (let i = 0; i < iterations; i++) {
      sum += checkTree(makeTree(depth));
    }
    total += sum;
  }
  total += checkTree(longLived);
  return total;
}

const cfg = parseFlags({ warmup: 2, iters: 5, depth: 21 });
const wNs = [], iNs = [];
let total = 0;
for (let w = 0; w < cfg.warmup; w++) {
  const t0 = nowNs();
  total = runBinaryTrees(cfg.depth);
  wNs.push(nowNs() - t0);
}
for (let it = 0; it < cfg.iters; it++) {
  const t0 = nowNs();
  total = runBinaryTrees(cfg.depth);
  iNs.push(nowNs() - t0);
}
printTimings(String(total), wNs, iNs);
