import java.lang.invoke.MethodHandles;
import java.lang.invoke.VarHandle;
import java.nio.ByteOrder;
import java.util.Arrays;

public final class HashMapChurn {
    private static final VarHandle LONG_LE =
        MethodHandles.byteArrayViewVarHandle(long[].class, ByteOrder.LITTLE_ENDIAN);

    private static final byte CTRL_EMPTY = (byte) 0x80;
    private static final byte CTRL_DELETED = (byte) 0xFE;
    private static final long EMPTY_MASK = 0x8080808080808080L;
    private static final long DELETED_MASK = 0xFEFEFEFEFEFEFEFEL;
    private static final long LO_MASK = 0x0101010101010101L;
    private static final long SEVEN_F = 0x7F7F7F7F7F7F7F7FL;

    private static final int STR_POOL_N = 262144;
    private static final byte[] HEX = {
        '0', '1', '2', '3', '4', '5', '6', '7',
        '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'
    };

    private static long matchByte(long g, long broadcastByte) {
        long x = g ^ broadcastByte;
        return ~(((x & SEVEN_F) + SEVEN_F) | x) & EMPTY_MASK;
    }

    private static long hashU64(long k) {
        k ^= k >>> 33;
        k *= 0xff51afd7ed558ccdL;
        k ^= k >>> 33;
        k *= 0xc4ceb9fe1a85ec53L;
        return k ^ (k >>> 33);
    }

    private static long hashBytes(byte[] buf, int off, int len) {
        if (len >= 8 && len <= 16) {
            long a = (long) LONG_LE.get(buf, off);
            long b = (long) LONG_LE.get(buf, off + len - 8);
            long h = (a ^ 0x9e3779b97f4a7c15L) * 0xbf58476d1ce4e5b9L;
            h ^= (b ^ (long) len) * 0x94d049bb133111ebL;
            return h ^ (h >>> 31);
        }
        long h = 0xcbf29ce484222325L;
        for (int i = 0; i < len; i++) {
            h ^= (buf[off + i] & 0xFFL);
            h *= 0x100000001b3L;
        }
        return h ^ (h >>> 32);
    }

    // ---- 8-way SWAR SwissTable u64 -> u32 ----
    private static final class U64Map {
        byte[] ctrl;
        long[] keys;
        int[] vals;
        int mask;
        int cap;
        int len;
        int growthLeft;

        U64Map(int initialCap) {
            alloc(initialCap);
        }

        private void alloc(int newCap) {
            this.cap = newCap;
            this.mask = newCap - 1;
            this.len = 0;
            this.growthLeft = (newCap * 7) >>> 3;
            this.ctrl = new byte[newCap + 8];
            Arrays.fill(this.ctrl, CTRL_EMPTY);
            this.keys = new long[newCap];
            this.vals = new int[newCap];
        }

        private void setCtrl(int i, byte c) {
            ctrl[i] = c;
            if (i < 8) ctrl[i + cap] = c;
        }

        void put(long key, int val) {
            if (growthLeft == 0) {
                int next = (len * 2 > cap) ? (cap << 1) : cap;
                rehash(next);
            }
            long h = hashU64(key);
            byte h2 = (byte) (h & 0x7FL);
            long h2Mask = (h2 & 0xFFL) * LO_MASK;
            final byte[] c = this.ctrl;
            final long[] ks = this.keys;
            final int m = this.mask;
            int pos = (int) (h >>> 7) & m;
            int firstDel = -1;

            for (;;) {
                long g = (long) LONG_LE.get(c, pos);
                long match = matchByte(g, h2Mask);
                while (match != 0L) {
                    int bit = Long.numberOfTrailingZeros(match) >>> 3;
                    int idx = (pos + bit) & m;
                    if (ks[idx] == key) {
                        this.vals[idx] = val;
                        return;
                    }
                    match &= match - 1L;
                }
                if (firstDel == -1) {
                    long del = matchByte(g, DELETED_MASK);
                    if (del != 0L) {
                        firstDel = (pos + (Long.numberOfTrailingZeros(del) >>> 3)) & m;
                    }
                }
                long empty = matchByte(g, EMPTY_MASK);
                if (empty != 0L) {
                    int target = (firstDel != -1) ? firstDel : ((pos + (Long.numberOfTrailingZeros(empty) >>> 3)) & m);
                    if (c[target] == CTRL_EMPTY) growthLeft--;
                    setCtrl(target, h2);
                    ks[target] = key;
                    this.vals[target] = val;
                    len++;
                    return;
                }
                pos = (pos + 8) & m;
            }
        }

        private void rehash(int newCap) {
            byte[] oldCtrl = this.ctrl;
            long[] oldKeys = this.keys;
            int[] oldVals = this.vals;
            int oldCap = this.cap;
            alloc(newCap);
            for (int i = 0; i < oldCap; i++) {
                if (oldCtrl[i] >= 0) {
                    put(oldKeys[i], oldVals[i]);
                }
            }
        }

        int getOrZero(long key) {
            long h = hashU64(key);
            long h2Mask = (h & 0x7FL) * LO_MASK;
            final byte[] c = this.ctrl;
            final long[] ks = this.keys;
            final int m = this.mask;
            int pos = (int) (h >>> 7) & m;

            for (;;) {
                long g = (long) LONG_LE.get(c, pos);
                long match = matchByte(g, h2Mask);
                while (match != 0L) {
                    int bit = Long.numberOfTrailingZeros(match) >>> 3;
                    int idx = (pos + bit) & m;
                    if (ks[idx] == key) {
                        return this.vals[idx];
                    }
                    match &= match - 1L;
                }
                if (matchByte(g, EMPTY_MASK) != 0L) return 0;
                pos = (pos + 8) & m;
            }
        }

        void remove(long key) {
            long h = hashU64(key);
            long h2Mask = (h & 0x7FL) * LO_MASK;
            final byte[] c = this.ctrl;
            final long[] ks = this.keys;
            final int m = this.mask;
            int pos = (int) (h >>> 7) & m;

            for (;;) {
                long g = (long) LONG_LE.get(c, pos);
                long match = matchByte(g, h2Mask);
                while (match != 0L) {
                    int bit = Long.numberOfTrailingZeros(match) >>> 3;
                    int idx = (pos + bit) & m;
                    if (ks[idx] == key) {
                        setCtrl(idx, CTRL_DELETED);
                        len--;
                        return;
                    }
                    match &= match - 1L;
                }
                if (matchByte(g, EMPTY_MASK) != 0L) return;
                pos = (pos + 8) & m;
            }
        }

        int sumValues() {
            int acc = 0;
            final byte[] c = this.ctrl;
            final int[] vs = this.vals;
            final int n = this.cap;
            for (int i = 0; i < n; i++) {
                if (c[i] >= 0) acc += vs[i];
            }
            return acc;
        }
    }

    // ---- 8-way SWAR SwissTable byte-slice -> u32 ----
    private static final class StrMap {
        final byte[] poolBuf;
        byte[] ctrl;
        int[] keyOff;
        int[] keyLen;
        int[] vals;
        int mask;
        int cap;
        int len;
        int growthLeft;

        StrMap(byte[] poolBuf, int initialCap) {
            this.poolBuf = poolBuf;
            alloc(initialCap);
        }

        private void alloc(int newCap) {
            this.cap = newCap;
            this.mask = newCap - 1;
            this.len = 0;
            this.growthLeft = (newCap * 7) >>> 3;
            this.ctrl = new byte[newCap + 8];
            Arrays.fill(this.ctrl, CTRL_EMPTY);
            this.keyOff = new int[newCap];
            this.keyLen = new int[newCap];
            this.vals = new int[newCap];
        }

        private void setCtrl(int i, byte c) {
            ctrl[i] = c;
            if (i < 8) ctrl[i + cap] = c;
        }

        private boolean eqKey(int o1, int o2, int l) {
            final byte[] pb = this.poolBuf;
            if (l >= 8 && l <= 16) {
                return (long) LONG_LE.get(pb, o1) == (long) LONG_LE.get(pb, o2)
                    && (long) LONG_LE.get(pb, o1 + l - 8) == (long) LONG_LE.get(pb, o2 + l - 8);
            }
            return Arrays.equals(pb, o1, o1 + l, pb, o2, o2 + l);
        }

        void put(int off, int klen, int val) {
            if (growthLeft == 0) {
                int next = (len * 2 > cap) ? (cap << 1) : cap;
                rehash(next);
            }
            long h = hashBytes(this.poolBuf, off, klen);
            byte h2 = (byte) (h & 0x7FL);
            long h2Mask = (h2 & 0xFFL) * LO_MASK;
            final byte[] c = this.ctrl;
            final int[] ko = this.keyOff;
            final int[] kl = this.keyLen;
            final int m = this.mask;
            int pos = (int) (h >>> 7) & m;
            int firstDel = -1;

            for (;;) {
                long g = (long) LONG_LE.get(c, pos);
                long match = matchByte(g, h2Mask);
                while (match != 0L) {
                    int bit = Long.numberOfTrailingZeros(match) >>> 3;
                    int idx = (pos + bit) & m;
                    if (kl[idx] == klen && eqKey(ko[idx], off, klen)) {
                        this.vals[idx] = val;
                        return;
                    }
                    match &= match - 1L;
                }
                if (firstDel == -1) {
                    long del = matchByte(g, DELETED_MASK);
                    if (del != 0L) {
                        firstDel = (pos + (Long.numberOfTrailingZeros(del) >>> 3)) & m;
                    }
                }
                long empty = matchByte(g, EMPTY_MASK);
                if (empty != 0L) {
                    int target = (firstDel != -1) ? firstDel : ((pos + (Long.numberOfTrailingZeros(empty) >>> 3)) & m);
                    if (c[target] == CTRL_EMPTY) growthLeft--;
                    setCtrl(target, h2);
                    ko[target] = off;
                    kl[target] = klen;
                    this.vals[target] = val;
                    len++;
                    return;
                }
                pos = (pos + 8) & m;
            }
        }

        private void rehash(int newCap) {
            byte[] oldCtrl = this.ctrl;
            int[] oldOff = this.keyOff;
            int[] oldLen = this.keyLen;
            int[] oldVals = this.vals;
            int oldCap = this.cap;
            alloc(newCap);
            for (int i = 0; i < oldCap; i++) {
                if (oldCtrl[i] >= 0) {
                    put(oldOff[i], oldLen[i], oldVals[i]);
                }
            }
        }

        int getOrZero(int off, int klen) {
            long h = hashBytes(this.poolBuf, off, klen);
            long h2Mask = (h & 0x7FL) * LO_MASK;
            final byte[] c = this.ctrl;
            final int[] ko = this.keyOff;
            final int[] kl = this.keyLen;
            final int m = this.mask;
            int pos = (int) (h >>> 7) & m;

            for (;;) {
                long g = (long) LONG_LE.get(c, pos);
                long match = matchByte(g, h2Mask);
                while (match != 0L) {
                    int bit = Long.numberOfTrailingZeros(match) >>> 3;
                    int idx = (pos + bit) & m;
                    if (kl[idx] == klen && eqKey(ko[idx], off, klen)) {
                        return this.vals[idx];
                    }
                    match &= match - 1L;
                }
                if (matchByte(g, EMPTY_MASK) != 0L) return 0;
                pos = (pos + 8) & m;
            }
        }

        void remove(int off, int klen) {
            long h = hashBytes(this.poolBuf, off, klen);
            long h2Mask = (h & 0x7FL) * LO_MASK;
            final byte[] c = this.ctrl;
            final int[] ko = this.keyOff;
            final int[] kl = this.keyLen;
            final int m = this.mask;
            int pos = (int) (h >>> 7) & m;

            for (;;) {
                long g = (long) LONG_LE.get(c, pos);
                long match = matchByte(g, h2Mask);
                while (match != 0L) {
                    int bit = Long.numberOfTrailingZeros(match) >>> 3;
                    int idx = (pos + bit) & m;
                    if (kl[idx] == klen && eqKey(ko[idx], off, klen)) {
                        setCtrl(idx, CTRL_DELETED);
                        len--;
                        return;
                    }
                    match &= match - 1L;
                }
                if (matchByte(g, EMPTY_MASK) != 0L) return;
                pos = (pos + 8) & m;
            }
        }

        int sumValues() {
            int acc = 0;
            final byte[] c = this.ctrl;
            final int[] vs = this.vals;
            final int n = this.cap;
            for (int i = 0; i < n; i++) {
                if (c[i] >= 0) acc += vs[i];
            }
            return acc;
        }
    }

    private static final class StrPool {
        final byte[] buf;
        final int[] offsets;
        final int[] lengths;

        StrPool(int seed) {
            this.buf = new byte[STR_POOL_N * 16 + 16];
            this.offsets = new int[STR_POOL_N];
            this.lengths = new int[STR_POOL_N];
            int st = seed ^ 0xCAFEBABE;
            int pos = 0;
            for (int i = 0; i < STR_POOL_N; i++) {
                st += 0x9e3779b9;
                int r = BenchUtil.mix32(st);
                offsets[i] = pos;
                buf[pos++] = 'k';
                buf[pos++] = '_';
                buf[pos++] = HEX[(r >>> 28) & 0xF];
                buf[pos++] = HEX[(r >>> 24) & 0xF];
                buf[pos++] = HEX[(r >>> 20) & 0xF];
                buf[pos++] = HEX[(r >>> 16) & 0xF];
                buf[pos++] = HEX[(r >>> 12) & 0xF];
                buf[pos++] = HEX[(r >>> 8) & 0xF];
                buf[pos++] = HEX[(r >>> 4) & 0xF];
                buf[pos++] = HEX[r & 0xF];
                buf[pos++] = '_';
                int lo = i & 0xFF;
                if (lo >= 16) {
                    buf[pos++] = HEX[lo >>> 4];
                }
                buf[pos++] = HEX[lo & 0xF];
                lengths[i] = pos - offsets[i];
            }
        }
    }

    private static int runChurn(long ops, int seed, StrPool pool) {
        long half = ops / 2L;
        int st = seed;
        int acc = 0;

        // Phase A: u64 -> u32
        U64Map umap = new U64Map(1 << 19);
        for (long i = 0; i < half; i++) {
            st += 0x9e3779b9;
            int r = BenchUtil.mix32(st);
            int idx = r & 0x7FFFF;
            long key = (((long) idx) << 20) | (long) (idx ^ 0x5A5A5);
            int act = r >>> 30;
            if (act < 2) {
                umap.put(key, r);
            } else if (act == 2) {
                acc += umap.getOrZero(key);
            } else {
                umap.remove(key);
            }
        }
        acc += umap.sumValues();

        // Phase B: short string -> u32
        StrMap smap = new StrMap(pool.buf, 1 << 18);
        final int[] offs = pool.offsets;
        final int[] lens = pool.lengths;
        for (long i = 0; i < half; i++) {
            st += 0x9e3779b9;
            int r = BenchUtil.mix32(st);
            int idx = r & 0x3FFFF;
            int act = r >>> 30;
            int off = offs[idx];
            int kl = lens[idx];
            if (act < 2) {
                smap.put(off, kl, r);
            } else if (act == 2) {
                acc += smap.getOrZero(off, kl);
            } else {
                smap.remove(off, kl);
            }
        }
        acc += smap.sumValues();

        return acc;
    }

    public static void main(String[] args) {
        int warmup = 2, iters = 5;
        long ops = 10000000L;
        int seed = 42;
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--ops".equals(args[i]) && i + 1 < args.length) ops = Long.parseLong(args[++i]);
            else if ("--seed".equals(args[i]) && i + 1 < args.length) seed = Integer.parseUnsignedInt(args[++i]);
        }

        StrPool pool = new StrPool(seed);
        long[] wNs = new long[warmup];
        long[] iNs = new long[iters];
        int acc = 0;

        for (int w = 0; w < warmup; w++) {
            long t0 = System.nanoTime();
            acc = runChurn(ops, seed, pool);
            wNs[w] = System.nanoTime() - t0;
        }
        for (int it = 0; it < iters; it++) {
            long t0 = System.nanoTime();
            acc = runChurn(ops, seed, pool);
            iNs[it] = System.nanoTime() - t0;
        }

        BenchUtil.printTimings(BenchUtil.hex8(acc), wNs, warmup, iNs, iters);
    }
}
