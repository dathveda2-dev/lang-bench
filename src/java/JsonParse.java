import java.io.IOException;
import java.lang.invoke.MethodHandles;
import java.lang.invoke.VarHandle;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.nio.file.Path;

public final class JsonParse {
    private static final VarHandle LONG_LE =
        MethodHandles.byteArrayViewVarHandle(long[].class, ByteOrder.LITTLE_ENDIAN);
    private static final VarHandle INT_LE =
        MethodHandles.byteArrayViewVarHandle(int[].class, ByteOrder.LITTLE_ENDIAN);

    private static final long LO_BITS = 0x0101010101010101L;
    private static final long HI_BITS = 0x8080808080808080L;
    private static final long QUOTE_MASK = 0x2222222222222222L;
    private static final long BSLASH_MASK = 0x5C5C5C5C5C5C5C5CL;

    // Little-endian packed ASCII constants for zero-branch key matching
    private static final int LE_META = 'm' | ('e' << 8) | ('t' << 16) | ('a' << 24);
    private static final int LE_SCOR = 's' | ('c' << 8) | ('o' << 16) | ('r' << 24);
    private static final int LE_ACTI = 'a' | ('c' << 8) | ('t' << 16) | ('i' << 24);
    private static final int LE_REGI = 'r' | ('e' << 8) | ('g' << 16) | ('i' << 24);
    private static final int LE_TRUE = 't' | ('r' << 8) | ('u' << 16) | ('e' << 24);
    private static final int LE_FALS = 'f' | ('a' << 8) | ('l' << 16) | ('s' << 24);
    private static final int LE_NULL = 'n' | ('u' << 8) | ('l' << 16) | ('l' << 24);
    private static final long LE_EU_CENTR =
        ('e' & 0xFFL) | (('u' & 0xFFL) << 8) | (('-' & 0xFFL) << 16) | (('c' & 0xFFL) << 24)
        | (('e' & 0xFFL) << 32) | (('n' & 0xFFL) << 40) | (('t' & 0xFFL) << 48) | (('r' & 0xFFL) << 56);
    private static final long LE_LATENCY_ =
        ('l' & 0xFFL) | (('a' & 0xFFL) << 8) | (('t' & 0xFFL) << 16) | (('e' & 0xFFL) << 24)
        | (('n' & 0xFFL) << 32) | (('c' & 0xFFL) << 40) | (('y' & 0xFFL) << 48) | (('_' & 0xFFL) << 56);
    private static final int LE_RETR = 'r' | ('e' << 8) | ('t' << 16) | ('r' << 24);

    private static int skipWs(byte[] b, int p, int e) {
        while (p < e) {
            byte c = b[p];
            if (c == ' ' || c == '\t' || c == '\r') p++;
            else break;
        }
        return p;
    }

    // Returns index of closing '"' (caller advances +1), or -1 on error.
    // Assumes p points to the opening '"'.
    private static int scanStrClose(byte[] b, int p, int e) {
        if (p >= e || b[p] != '"') return -1;
        p++;
        while (p + 8 <= e) {
            long w = (long) LONG_LE.get(b, p);
            long xq = w ^ QUOTE_MASK;
            long mq = (xq - LO_BITS) & ~xq & HI_BITS;
            long xb = w ^ BSLASH_MASK;
            long mb = (xb - LO_BITS) & ~xb & HI_BITS;
            long m = mq | mb;
            if (m == 0L) {
                p += 8;
                continue;
            }
            p += Long.numberOfTrailingZeros(m) >>> 3;
            if (b[p] == '"') return p;
            p += 2;
        }
        while (p < e) {
            byte c = b[p];
            if (c == '"') return p;
            if (c == '\\') {
                p += 2;
                if (p > e) return -1;
            } else {
                p++;
            }
        }
        return -1;
    }

    private static int skipArray(byte[] b, int p, int e) {
        p++; // '['
        if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
        if (p < e && b[p] == ']') return p + 1;
        for (;;) {
            p = skipValue(b, p, e);
            if (p < 0) return -1;
            if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
            if (p >= e) return -1;
            byte c = b[p];
            if (c == ',') {
                p++;
                if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                continue;
            }
            if (c == ']') return p + 1;
            return -1;
        }
    }

    private static int skipObject(byte[] b, int p, int e) {
        p++; // '{'
        if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
        if (p < e && b[p] == '}') return p + 1;
        for (;;) {
            int q = scanStrClose(b, p, e);
            if (q < 0) return -1;
            p = q + 1;
            if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
            if (p >= e || b[p] != ':') return -1;
            p++;
            if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
            p = skipValue(b, p, e);
            if (p < 0) return -1;
            if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
            if (p >= e) return -1;
            byte c = b[p];
            if (c == ',') {
                p++;
                if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                continue;
            }
            if (c == '}') return p + 1;
            return -1;
        }
    }

    private static int skipValue(byte[] b, int p, int e) {
        if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
        if (p >= e) return -1;
        byte c = b[p];
        if (c == '"') {
            int q = scanStrClose(b, p, e);
            return (q < 0) ? -1 : (q + 1);
        }
        if (c == '-' || (c >= '0' && c <= '9')) {
            if (c == '-') p++;
            while (p < e && b[p] >= '0' && b[p] <= '9') p++;
            if (p < e && b[p] == '.') {
                p++;
                while (p < e && b[p] >= '0' && b[p] <= '9') p++;
            }
            if (p < e && (b[p] == 'e' || b[p] == 'E')) {
                p++;
                if (p < e && (b[p] == '+' || b[p] == '-')) p++;
                while (p < e && b[p] >= '0' && b[p] <= '9') p++;
            }
            return p;
        }
        if (c == '[') return skipArray(b, p, e);
        if (c == '{') return skipObject(b, p, e);
        if (c == 't' && p + 4 <= e && (int) INT_LE.get(b, p) == LE_TRUE) return p + 4;
        if (c == 'f' && p + 5 <= e && (int) INT_LE.get(b, p) == LE_FALS && b[p + 4] == 'e') return p + 5;
        if (c == 'n' && p + 4 <= e && (int) INT_LE.get(b, p) == LE_NULL) return p + 4;
        return -1;
    }

    private static long[] parseNdjson(byte[] b, int e) {
        long count = 0L;
        long sumCents = 0L;
        long sumLatency = 0L;
        int p = 0;

        while (p < e) {
            byte c0 = b[p];
            if (c0 != '{') {
                while (p < e) {
                    byte c = b[p];
                    if (c == '\n' || c == '\r' || c == ' ' || c == '\t') p++;
                    else break;
                }
                if (p >= e) break;
                if (b[p] != '{') throw new RuntimeException("JSON parse error");
            }
            p++;

            boolean active = false;
            boolean regionMatch = false;
            long scoreCents = 0L;
            long latencyMs = 0L;
            long retries = 999L;

            if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
            while (p < e && b[p] != '}') {
                int q = scanStrClose(b, p, e);
                if (q < 0) throw new RuntimeException("Bad key");
                int k = p + 1;
                int kl = q - k;
                p = q + 1;
                if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                if (p >= e || b[p] != ':') throw new RuntimeException("Expected :");
                p++;
                if (p < e && b[p] <= ' ') p = skipWs(b, p, e);

                if (kl == 6) {
                    int k4 = (int) INT_LE.get(b, k);
                    if (k4 == LE_ACTI && b[k + 4] == 'v' && b[k + 5] == 'e') {
                        if (p + 4 <= e && (int) INT_LE.get(b, p) == LE_TRUE) {
                            active = true;
                            p += 4;
                        } else if (p + 5 <= e && (int) INT_LE.get(b, p) == LE_FALS && b[p + 4] == 'e') {
                            active = false;
                            p += 5;
                        } else {
                            throw new RuntimeException("Bad bool");
                        }
                    } else if (k4 == LE_REGI && b[k + 4] == 'o' && b[k + 5] == 'n') {
                        int rq = scanStrClose(b, p, e);
                        if (rq < 0) throw new RuntimeException("Bad region");
                        int rs = p + 1;
                        int rl = rq - rs;
                        regionMatch = (rl == 10
                            && (long) LONG_LE.get(b, rs) == LE_EU_CENTR
                            && b[rs + 8] == 'a' && b[rs + 9] == 'l');
                        p = rq + 1;
                    } else {
                        p = skipValue(b, p, e);
                        if (p < 0) throw new RuntimeException("Bad val");
                    }
                } else if (kl == 5 && (int) INT_LE.get(b, k) == LE_SCOR && b[k + 4] == 'e') {
                    boolean neg = false;
                    if (p < e && b[p] == '-') { neg = true; p++; }
                    if (p >= e) throw new RuntimeException("Bad score");
                    int d = b[p] - '0';
                    if (d < 0 || d > 9) throw new RuntimeException("Bad score");
                    long whole = d;
                    p++;
                    while (p < e) {
                        d = b[p] - '0';
                        if (d < 0 || d > 9) break;
                        whole = whole * 10L + d;
                        p++;
                    }
                    long frac = 0L;
                    int fdigits = 0;
                    if (p < e && b[p] == '.') {
                        p++;
                        while (p < e) {
                            d = b[p] - '0';
                            if (d < 0 || d > 9) break;
                            if (fdigits < 2) {
                                frac = frac * 10L + d;
                                fdigits++;
                            }
                            p++;
                        }
                    }
                    while (fdigits < 2) { frac *= 10L; fdigits++; }
                    long res = whole * 100L + frac;
                    scoreCents = neg ? -res : res;
                } else if (kl == 4 && (int) INT_LE.get(b, k) == LE_META) {
                    if (p >= e || b[p] != '{') throw new RuntimeException("Bad meta");
                    p++;
                    if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                    while (p < e && b[p] != '}') {
                        int mq = scanStrClose(b, p, e);
                        if (mq < 0) throw new RuntimeException("Bad meta key");
                        int mk = p + 1;
                        int mkl = mq - mk;
                        p = mq + 1;
                        if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                        if (p >= e || b[p] != ':') throw new RuntimeException("Expected :");
                        p++;
                        if (p < e && b[p] <= ' ') p = skipWs(b, p, e);

                        if (mkl == 10 && (long) LONG_LE.get(b, mk) == LE_LATENCY_
                                && b[mk + 8] == 'm' && b[mk + 9] == 's') {
                            boolean neg = false;
                            if (p < e && b[p] == '-') { neg = true; p++; }
                            int d = b[p] - '0';
                            if (d < 0 || d > 9) throw new RuntimeException("Bad latency_ms");
                            long v = d;
                            p++;
                            while (p < e) {
                                d = b[p] - '0';
                                if (d < 0 || d > 9) break;
                                v = v * 10L + d;
                                p++;
                            }
                            latencyMs = neg ? -v : v;
                        } else if (mkl == 7 && (int) INT_LE.get(b, mk) == LE_RETR
                                && b[mk + 4] == 'i' && b[mk + 5] == 'e' && b[mk + 6] == 's') {
                            boolean neg = false;
                            if (p < e && b[p] == '-') { neg = true; p++; }
                            int d = b[p] - '0';
                            if (d < 0 || d > 9) throw new RuntimeException("Bad retries");
                            long v = d;
                            p++;
                            while (p < e) {
                                d = b[p] - '0';
                                if (d < 0 || d > 9) break;
                                v = v * 10L + d;
                                p++;
                            }
                            retries = neg ? -v : v;
                        } else {
                            p = skipValue(b, p, e);
                            if (p < 0) throw new RuntimeException("Bad meta val");
                        }
                        if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                        if (p < e && b[p] == ',') {
                            p++;
                            if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                        }
                    }
                    if (p >= e || b[p] != '}') throw new RuntimeException("Expected }");
                    p++;
                } else {
                    p = skipValue(b, p, e);
                    if (p < 0) throw new RuntimeException("Bad val");
                }
                if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                if (p < e && b[p] == ',') {
                    p++;
                    if (p < e && b[p] <= ' ') p = skipWs(b, p, e);
                }
            }
            if (p >= e || b[p] != '}') throw new RuntimeException("Expected }");
            p++;

            if (active && regionMatch && retries <= 2L) {
                count++;
                sumCents += scoreCents;
                sumLatency += latencyMs;
            }
        }

        return new long[] {count, sumCents, sumLatency};
    }

    public static void main(String[] args) throws IOException {
        int warmup = 2, iters = 5;
        String file = "data/events_100mb.ndjson";
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--file".equals(args[i]) && i + 1 < args.length) file = args[++i];
        }

        byte[] raw = Files.readAllBytes(Path.of(file));
        int sz = raw.length;
        byte[] buf = new byte[sz + 32];
        System.arraycopy(raw, 0, buf, 0, sz);

        long[] wNs = new long[warmup];
        long[] iNs = new long[iters];
        long[] agg = new long[3];

        for (int w = 0; w < warmup; w++) {
            long t0 = System.nanoTime();
            agg = parseNdjson(buf, sz);
            wNs[w] = System.nanoTime() - t0;
        }
        for (int it = 0; it < iters; it++) {
            long t0 = System.nanoTime();
            agg = parseNdjson(buf, sz);
            iNs[it] = System.nanoTime() - t0;
        }

        String chk = agg[0] + ":" + agg[1] + ":" + agg[2];
        BenchUtil.printTimings(chk, wNs, warmup, iNs, iters);
    }
}
