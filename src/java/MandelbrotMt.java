import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import jdk.incubator.vector.DoubleVector;
import jdk.incubator.vector.VectorOperators;
import jdk.incubator.vector.VectorSpecies;

public final class MandelbrotMt {
    private static final VectorSpecies<Double> SP = DoubleVector.SPECIES_256;
    private static final int[] REV4 = {0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15};
    private static final int ROW_CHUNK = 16;

    private static void computeRows(int size, int rowBytes, double invN, double[] crTbl,
                                    byte[] out, AtomicInteger nextRow) {
        final DoubleVector vfour = DoubleVector.broadcast(SP, 4.0);
        final DoubleVector vtwo = DoubleVector.broadcast(SP, 2.0);
        final int[] rev4 = REV4;

        for (;;) {
            int yStart = nextRow.getAndAdd(ROW_CHUNK);
            if (yStart >= size) break;
            int yEnd = Math.min(yStart + ROW_CHUNK, size);

            for (int y = yStart; y < yEnd; y++) {
                DoubleVector ci = DoubleVector.broadcast(SP, Math.fma((double) y, invN, -1.0));
                int rowOff = y * rowBytes;

                for (int xb = 0; xb < rowBytes; xb++) {
                    int x = xb << 3;
                    DoubleVector cr0 = DoubleVector.fromArray(SP, crTbl, x);
                    DoubleVector cr1 = DoubleVector.fromArray(SP, crTbl, x + 4);
                    DoubleVector zr0 = cr0, zi0 = ci;
                    DoubleVector zr1 = cr1, zi1 = ci;
                    DoubleVector tr0 = zr0.mul(zr0), ti0 = zi0.mul(zi0);
                    DoubleVector tr1 = zr1.mul(zr1), ti1 = zi1.mul(zi1);

                    for (int iter = 0; iter < 49; iter++) {
                        if ((iter & 3) == 3) {
                            if (!tr0.add(ti0).compare(VectorOperators.LE, vfour).anyTrue()
                                && !tr1.add(ti1).compare(VectorOperators.LE, vfour).anyTrue()) {
                                break;
                            }
                        }
                        zi0 = zr0.mul(vtwo).fma(zi0, ci);
                        zr0 = tr0.sub(ti0).add(cr0);
                        tr0 = zr0.mul(zr0);
                        ti0 = zi0.mul(zi0);

                        zi1 = zr1.mul(vtwo).fma(zi1, ci);
                        zr1 = tr1.sub(ti1).add(cr1);
                        tr1 = zr1.mul(zr1);
                        ti1 = zi1.mul(zi1);
                    }

                    int m0 = (int) tr0.add(ti0).compare(VectorOperators.LE, vfour).toLong();
                    int m1 = (int) tr1.add(ti1).compare(VectorOperators.LE, vfour).toLong();
                    out[rowOff + xb] = (byte) ((rev4[m0] << 4) | rev4[m1]);
                }
            }
        }
    }

    private static int runMandelbrot(int size, int threads, double[] crTbl, byte[] out,
                                     ExecutorService pool) throws InterruptedException {
        int rowBytes = size >>> 3;
        double invN = 2.0 / (double) size;
        for (int x = 0; x < size; x++) {
            crTbl[x] = Math.fma((double) x, invN, -1.5);
        }

        AtomicInteger nextRow = new AtomicInteger(0);
        if (threads <= 1) {
            computeRows(size, rowBytes, invN, crTbl, out, nextRow);
        } else {
            CountDownLatch latch = new CountDownLatch(threads);
            for (int t = 0; t < threads; t++) {
                pool.execute(() -> {
                    try {
                        computeRows(size, rowBytes, invN, crTbl, out, nextRow);
                    } finally {
                        latch.countDown();
                    }
                });
            }
            latch.await();
        }

        int total = size * rowBytes;
        int h = 0x811c9dc5;
        for (int i = 0; i < total; i++) {
            h = (h ^ (out[i] & 0xFF)) * 0x01000193;
        }
        return h;
    }

    public static void main(String[] args) throws Exception {
        int warmup = 1, iters = 5, size = 16000, threads = 16;
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--size".equals(args[i]) && i + 1 < args.length) size = Integer.parseInt(args[++i]);
            else if ("--threads".equals(args[i]) && i + 1 < args.length) threads = Integer.parseInt(args[++i]);
        }

        double[] crTbl = new double[size];
        byte[] buf = new byte[size * (size >>> 3)];
        ExecutorService pool = (threads > 1) ? Executors.newFixedThreadPool(threads) : null;
        try {
            long[] wNs = new long[warmup];
            long[] iNs = new long[iters];
            int h = 0;

            for (int w = 0; w < warmup; w++) {
                long t0 = System.nanoTime();
                h = runMandelbrot(size, threads, crTbl, buf, pool);
                wNs[w] = System.nanoTime() - t0;
            }
            for (int it = 0; it < iters; it++) {
                long t0 = System.nanoTime();
                h = runMandelbrot(size, threads, crTbl, buf, pool);
                iNs[it] = System.nanoTime() - t0;
            }

            BenchUtil.printTimings(BenchUtil.hex8(h), wNs, warmup, iNs, iters);
        } finally {
            if (pool != null) pool.shutdown();
        }
    }
}
