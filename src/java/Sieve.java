import java.lang.invoke.MethodHandles;
import java.lang.invoke.VarHandle;
import java.nio.ByteOrder;

public final class Sieve {
    private static final int SEG_BYTES = 32768;
    private static final int SEG_MASK = SEG_BYTES - 1;
    private static final int SEG_BITS = SEG_BYTES * 8;
    private static final int PAT_PERIOD = 3 * 5 * 7 * 11 * 13; // 15015
    private static final VarHandle LONG_LE =
        MethodHandles.byteArrayViewVarHandle(long[].class, ByteOrder.LITTLE_ENDIAN);

    private static void markSegment(byte[] seg, int segBits, int[] primes, long[] nextIdx,
                                    int nprimes, long low, long high) {
        for (int k = 0; k < nprimes; k++) {
            long j = nextIdx[k];
            if (j >= high) continue;
            int p = primes[k];
            int loc = (int) (j - low);
            int lim3 = segBits - (p + p + p);
            while (loc < lim3) {
                seg[(loc >>> 3) & SEG_MASK] |= (byte) (1 << (loc & 7)); loc += p;
                seg[(loc >>> 3) & SEG_MASK] |= (byte) (1 << (loc & 7)); loc += p;
                seg[(loc >>> 3) & SEG_MASK] |= (byte) (1 << (loc & 7)); loc += p;
                seg[(loc >>> 3) & SEG_MASK] |= (byte) (1 << (loc & 7)); loc += p;
            }
            while (loc < segBits) {
                seg[(loc >>> 3) & SEG_MASK] |= (byte) (1 << (loc & 7));
                loc += p;
            }
            nextIdx[k] = low + loc;
        }
    }

    private static long countSegment(byte[] seg, int segBytes) {
        int fullEnd = segBytes & ~7;
        long segPrimes = 0L;
        for (int b = 0; b < fullEnd; b += 8) {
            long w = (long) LONG_LE.get(seg, b);
            segPrimes += Long.bitCount(~w);
        }
        for (int b = fullEnd; b < segBytes; b++) {
            segPrimes += Integer.bitCount((~seg[b]) & 0xFF);
        }
        return segPrimes;
    }

    private static long[] runSieve(long limit) {
        if (limit < 2) return new long[] {0L, 0L};
        if (limit == 2) return new long[] {1L, 2L};

        int sq = (int) Math.sqrt((double) limit) + 1;
        boolean[] smallComp = new boolean[sq + 2];
        int[] primes = new int[sq / 2 + 16];
        long[] nextIdx = new long[sq / 2 + 16];
        int nprimes = 0;

        for (int i = 3; i <= sq; i += 2) {
            if (!smallComp[i]) {
                if (i > 13) {
                    primes[nprimes] = i;
                    nextIdx[nprimes] = ((long) i * (long) i - 3L) >>> 1;
                    nprimes++;
                }
                long ii = (long) i * (long) i;
                if (ii <= sq) {
                    for (int j = (int) ii; j <= sq; j += (i << 1)) {
                        smallComp[j] = true;
                    }
                }
            }
        }

        // Build cyclic pre-sieved pattern for primes 3, 5, 7, 11, 13
        byte[] pat = new byte[PAT_PERIOD + SEG_BYTES + 64];
        final int[] pre = {3, 5, 7, 11, 13};
        int patBits = PAT_PERIOD * 8;
        for (int k = 0; k < 5; k++) {
            int p = pre[k];
            int start = (p - 3) >>> 1;
            for (int idx = start; idx < patBits; idx += p) {
                pat[idx >>> 3] |= (byte) (1 << (idx & 7));
            }
        }
        for (int off = PAT_PERIOD; off < PAT_PERIOD + SEG_BYTES; off += PAT_PERIOD) {
            int chunk = Math.min(PAT_PERIOD, PAT_PERIOD + SEG_BYTES - off);
            System.arraycopy(pat, 0, pat, off, chunk);
        }

        byte[] seg = new byte[SEG_BYTES];
        long maxBit = (limit - 3L) >>> 1;
        long totalBits = maxBit + 1L;

        long count = 1L; // prime 2
        long largest = 2L;
        for (int k = 0; k < 5; k++) {
            if (pre[k] <= limit) {
                count++;
                largest = pre[k];
            }
        }

        for (long low = 0L; low < totalBits; low += SEG_BITS) {
            long high = low + SEG_BITS;
            if (high > totalBits) high = totalBits;
            int segBits = (int) (high - low);
            int segBytes = (segBits + 7) >>> 3;

            int patOff = (int) ((low >>> 3) % PAT_PERIOD);
            System.arraycopy(pat, patOff, seg, 0, segBytes);

            markSegment(seg, segBits, primes, nextIdx, nprimes, low, high);

            int rem = segBits & 7;
            if (rem != 0) {
                seg[segBytes - 1] |= (byte) (~((1 << rem) - 1));
            }

            long segPrimes = countSegment(seg, segBytes);
            count += segPrimes;

            if (segPrimes > 0L) {
                for (int b = segBytes - 1; b >= 0; b--) {
                    int inv = (~seg[b]) & 0xFF;
                    if (inv != 0) {
                        int bit = 31 - Integer.numberOfLeadingZeros(inv);
                        long idx = low + ((long) b << 3) + bit;
                        long cand = (idx << 1) + 3L;
                        if (cand <= limit && cand > largest) largest = cand;
                        break;
                    }
                }
            }
        }

        return new long[] {count, largest};
    }

    public static void main(String[] args) {
        int warmup = 2, iters = 7;
        long limit = 1000000000L;
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--limit".equals(args[i]) && i + 1 < args.length) limit = Long.parseLong(args[++i]);
        }

        long[] wNs = new long[warmup];
        long[] iNs = new long[iters];
        long[] res = new long[2];

        for (int w = 0; w < warmup; w++) {
            long t0 = System.nanoTime();
            res = runSieve(limit);
            wNs[w] = System.nanoTime() - t0;
        }
        for (int it = 0; it < iters; it++) {
            long t0 = System.nanoTime();
            res = runSieve(limit);
            iNs[it] = System.nanoTime() - t0;
        }

        BenchUtil.printTimings(res[0] + ":" + res[1], wNs, warmup, iNs, iters);
    }
}
