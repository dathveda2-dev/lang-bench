public final class BinaryTrees {
    private static final class Node {
        final Node left;
        final Node right;

        Node(Node left, Node right) {
            this.left = left;
            this.right = right;
        }
    }

    private static Node makeTree(int depth) {
        if (depth > 0) {
            return new Node(makeTree(depth - 1), makeTree(depth - 1));
        }
        return new Node(null, null);
    }

    private static long checkTree(Node n) {
        if (n.left == null) {
            return 1L;
        }
        return 1L + checkTree(n.left) + checkTree(n.right);
    }

    private static long runBinaryTrees(int maxDepth) {
        final int minDepth = 4;
        if (maxDepth < minDepth + 2) maxDepth = minDepth + 2;
        final int stretchDepth = maxDepth + 1;

        long total = checkTree(makeTree(stretchDepth));

        Node longLived = makeTree(maxDepth);

        for (int depth = minDepth; depth <= maxDepth; depth += 2) {
            int iterations = 1 << (maxDepth - depth + minDepth);
            long sum = 0L;
            for (int i = 0; i < iterations; i++) {
                sum += checkTree(makeTree(depth));
            }
            total += sum;
        }

        total += checkTree(longLived);
        return total;
    }

    public static void main(String[] args) {
        int warmup = 2, iters = 5, depth = 21;
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--depth".equals(args[i]) && i + 1 < args.length) depth = Integer.parseInt(args[++i]);
        }

        long[] wNs = new long[warmup];
        long[] iNs = new long[iters];
        long total = 0L;

        for (int w = 0; w < warmup; w++) {
            long t0 = System.nanoTime();
            total = runBinaryTrees(depth);
            wNs[w] = System.nanoTime() - t0;
        }
        for (int it = 0; it < iters; it++) {
            long t0 = System.nanoTime();
            total = runBinaryTrees(depth);
            iNs[it] = System.nanoTime() - t0;
        }

        BenchUtil.printTimings(Long.toString(total), wNs, warmup, iNs, iters);
    }
}
