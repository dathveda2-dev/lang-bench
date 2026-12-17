public final class BenchUtil {
    private static final char[] HEX = {
        '0', '1', '2', '3', '4', '5', '6', '7',
        '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'
    };

    private BenchUtil() {}

    public static int mix32(int s) {
        int z = s;
        z = (z ^ (z >>> 16)) * 0x85ebca6b;
        z = (z ^ (z >>> 13)) * 0xc2b2ae35;
        return z ^ (z >>> 16);
    }

    public static String hex8(int v) {
        char[] c = new char[8];
        c[0] = HEX[(v >>> 28) & 0xF];
        c[1] = HEX[(v >>> 24) & 0xF];
        c[2] = HEX[(v >>> 20) & 0xF];
        c[3] = HEX[(v >>> 16) & 0xF];
        c[4] = HEX[(v >>> 12) & 0xF];
        c[5] = HEX[(v >>> 8) & 0xF];
        c[6] = HEX[(v >>> 4) & 0xF];
        c[7] = HEX[v & 0xF];
        return new String(c);
    }

    public static void printTimings(String checksum, long[] warmupNs, int warmup, long[] iterNs, int iters) {
        StringBuilder sb = new StringBuilder(256);
        sb.append("CHECKSUM=").append(checksum).append('\n');
        sb.append("WARMUP_NS=");
        for (int i = 0; i < warmup; i++) {
            if (i != 0) sb.append(',');
            sb.append(warmupNs[i]);
        }
        sb.append('\n');
        sb.append("ITER_NS=");
        for (int i = 0; i < iters; i++) {
            if (i != 0) sb.append(',');
            sb.append(iterNs[i]);
        }
        sb.append('\n');
        System.out.print(sb.toString());
        System.out.flush();
    }
}
