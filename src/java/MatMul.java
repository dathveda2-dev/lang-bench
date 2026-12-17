import java.util.Arrays;
import java.util.Locale;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import jdk.incubator.vector.DoubleVector;
import jdk.incubator.vector.VectorSpecies;

public final class MatMul {
    private static final VectorSpecies<Double> SP = DoubleVector.SPECIES_256;
    private static final int MC = 64;
    private static final int KC = 256;
    private static final int NC = 256;
    private static final int MR = 4;
    private static final int NR = 8;

    private static void microKernel4x8(int kc,
                                       double[] A, int aBase, int lda,
                                       double[] Bpack, int bBase,
                                       double[] C, int cBase, int ldc) {
        int c0 = cBase;
        int c1 = c0 + ldc;
        int c2 = c1 + ldc;
        int c3 = c2 + ldc;

        DoubleVector c00 = DoubleVector.fromArray(SP, C, c0);
        DoubleVector c01 = DoubleVector.fromArray(SP, C, c0 + 4);
        DoubleVector c10 = DoubleVector.fromArray(SP, C, c1);
        DoubleVector c11 = DoubleVector.fromArray(SP, C, c1 + 4);
        DoubleVector c20 = DoubleVector.fromArray(SP, C, c2);
        DoubleVector c21 = DoubleVector.fromArray(SP, C, c2 + 4);
        DoubleVector c30 = DoubleVector.fromArray(SP, C, c3);
        DoubleVector c31 = DoubleVector.fromArray(SP, C, c3 + 4);

        int a0 = aBase;
        int a1 = a0 + lda;
        int a2 = a1 + lda;
        int a3 = a2 + lda;
        int bp = bBase;

        for (int p = 0; p < kc; p++) {
            DoubleVector b0 = DoubleVector.fromArray(SP, Bpack, bp);
            DoubleVector b1 = DoubleVector.fromArray(SP, Bpack, bp + 4);
            bp += 8;

            DoubleVector va0 = DoubleVector.broadcast(SP, A[a0 + p]);
            c00 = va0.fma(b0, c00);
            c01 = va0.fma(b1, c01);

            DoubleVector va1 = DoubleVector.broadcast(SP, A[a1 + p]);
            c10 = va1.fma(b0, c10);
            c11 = va1.fma(b1, c11);

            DoubleVector va2 = DoubleVector.broadcast(SP, A[a2 + p]);
            c20 = va2.fma(b0, c20);
            c21 = va2.fma(b1, c21);

            DoubleVector va3 = DoubleVector.broadcast(SP, A[a3 + p]);
            c30 = va3.fma(b0, c30);
            c31 = va3.fma(b1, c31);
        }

        c00.intoArray(C, c0);
        c01.intoArray(C, c0 + 4);
        c10.intoArray(C, c1);
        c11.intoArray(C, c1 + 4);
        c20.intoArray(C, c2);
        c21.intoArray(C, c2 + 4);
        c30.intoArray(C, c3);
        c31.intoArray(C, c3 + 4);
    }

    private static void packBAll(int n, double[] B, double[] Bpack, int threads, ExecutorService pool) throws InterruptedException {
        int nstripsTotal = (n + NR - 1) / NR;
        if (threads <= 1) {
            packBRange(n, B, Bpack, 0, nstripsTotal);
            return;
        }
        CountDownLatch latch = new CountDownLatch(threads);
        for (int t = 0; t < threads; t++) {
            final int sStart = (t * nstripsTotal) / threads;
            final int sEnd = ((t + 1) * nstripsTotal) / threads;
            pool.execute(() -> {
                try {
                    packBRange(n, B, Bpack, sStart, sEnd);
                } finally {
                    latch.countDown();
                }
            });
        }
        latch.await();
    }

    private static void packBRange(int n, double[] B, double[] Bpack, int sStart, int sEnd) {
        for (int s = sStart; s < sEnd; s++) {
            int j0 = s * NR;
            int w = Math.min(NR, n - j0);
            int dstStrip = s * n * NR;
            if (w == NR) {
                for (int p = 0; p < n; p++) {
                    System.arraycopy(B, p * n + j0, Bpack, dstStrip + p * NR, NR);
                }
            } else {
                for (int p = 0; p < n; p++) {
                    int srcOff = p * n + j0;
                    int dstOff = dstStrip + p * NR;
                    for (int jj = 0; jj < w; jj++) Bpack[dstOff + jj] = B[srcOff + jj];
                    for (int jj = w; jj < NR; jj++) Bpack[dstOff + jj] = 0.0;
                }
            }
        }
    }

    private static void computeRowBand(int n, double[] A, double[] Bpack, double[] C, int rStart, int rEnd) {
        if (rStart >= rEnd) return;
        Arrays.fill(C, rStart * n, rEnd * n, 0.0);

        for (int jc = 0; jc < n; jc += NC) {
            int nc = Math.min(NC, n - jc);
            int sBegin = jc / NR;
            int nstrips = (nc + NR - 1) / NR;
            for (int pc = 0; pc < n; pc += KC) {
                int kc = Math.min(KC, n - pc);
                for (int ic = rStart; ic < rEnd; ic += MC) {
                    int mc = Math.min(MC, rEnd - ic);
                    for (int s = 0; s < nstrips; s++) {
                        int stripIdx = sBegin + s;
                        int j0 = stripIdx * NR;
                        int w = Math.min(NR, jc + nc - j0);
                        int bpBase = stripIdx * n * NR + pc * NR;
                        int i = 0;
                        if (w == NR) {
                            for (; i + MR <= mc; i += MR) {
                                microKernel4x8(kc,
                                    A, (ic + i) * n + pc, n,
                                    Bpack, bpBase,
                                    C, (ic + i) * n + j0, n);
                            }
                        }
                        for (; i < mc; i++) {
                            int cOff = (ic + i) * n + j0;
                            int aOff = (ic + i) * n + pc;
                            for (int p = 0; p < kc; p++) {
                                double a = A[aOff + p];
                                int bp = bpBase + p * NR;
                                for (int jj = 0; jj < w; jj++) {
                                    C[cOff + jj] += a * Bpack[bp + jj];
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static void matmul(int n, double[] A, double[] B, double[] Bpack, double[] C,
                               int threads, ExecutorService pool) throws InterruptedException {
        packBAll(n, B, Bpack, threads, pool);
        if (threads <= 1) {
            computeRowBand(n, A, Bpack, C, 0, n);
            return;
        }
        int blocks4 = (n + MR - 1) / MR;
        CountDownLatch latch = new CountDownLatch(threads);
        for (int t = 0; t < threads; t++) {
            final int rStart = Math.min(n, ((t * blocks4) / threads) * MR);
            final int rEnd = Math.min(n, (((t + 1) * blocks4) / threads) * MR);
            pool.execute(() -> {
                try {
                    computeRowBand(n, A, Bpack, C, rStart, rEnd);
                } finally {
                    latch.countDown();
                }
            });
        }
        latch.await();
    }

    public static void main(String[] args) throws Exception {
        int warmup = 1, iters = 5, n = 2048, seed = 42, threads = 16;
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--size".equals(args[i]) && i + 1 < args.length) n = Integer.parseInt(args[++i]);
            else if ("--seed".equals(args[i]) && i + 1 < args.length) seed = Integer.parseInt(args[++i]);
            else if ("--threads".equals(args[i]) && i + 1 < args.length) threads = Integer.parseInt(args[++i]);
        }

        int elems = n * n;
        double[] A = new double[elems];
        double[] B = new double[elems];
        double[] C = new double[elems];
        int nstrips = (n + NR - 1) / NR;
        double[] Bpack = new double[nstrips * n * NR];

        final double inv512 = 1.0 / 512.0;
        for (int i = 0; i < n; i++) {
            int row = i * n;
            for (int j = 0; j < n; j++) {
                A[row + j] = (double) (((i * 131 + j * 17 + seed) & 1023) - 512) * inv512;
                B[row + j] = (double) (((i * 37 + j * 197 + seed) & 1023) - 512) * inv512;
            }
        }

        ExecutorService pool = (threads > 1) ? Executors.newFixedThreadPool(threads) : null;
        try {
            long[] wNs = new long[warmup];
            long[] iNs = new long[iters];

            for (int w = 0; w < warmup; w++) {
                long t0 = System.nanoTime();
                matmul(n, A, B, Bpack, C, threads, pool);
                wNs[w] = System.nanoTime() - t0;
            }
            for (int it = 0; it < iters; it++) {
                long t0 = System.nanoTime();
                matmul(n, A, B, Bpack, C, threads, pool);
                iNs[it] = System.nanoTime() - t0;
            }

            double trace = 0.0, sq = 0.0;
            for (int i = 0; i < n; i++) trace += C[i * n + i];
            for (int k = 0; k < elems; k++) sq += C[k] * C[k];

            String chk = String.format(Locale.ROOT, "%.6f %.6f", trace, Math.sqrt(sq));
            BenchUtil.printTimings(chk, wNs, warmup, iNs, iters);
        } finally {
            if (pool != null) pool.shutdown();
        }
    }
}
