public final class ColdStart {
    public static void main(String[] args) {
        int seed = 42;
        if (args.length > 0) {
            String s = args[0];
            int n = s.length();
            int v = 0;
            for (int i = 0; i < n; i++) {
                char c = s.charAt(i);
                if (c >= '0' && c <= '9') {
                    v = v * 10 + (c - '0');
                }
            }
            seed = v;
        }
        int h = 0x811c9dc5;
        for (int i = 0; i < 10000; i++) {
            int b = ((seed * 31 + i * 17) ^ (i >>> 3)) & 0xFF;
            h = (h ^ b) * 0x01000193;
        }
        final byte[] hex = {
            '0', '1', '2', '3', '4', '5', '6', '7',
            '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'
        };
        byte[] out = new byte[18];
        out[0] = 'C'; out[1] = 'H'; out[2] = 'E'; out[3] = 'C';
        out[4] = 'K'; out[5] = 'S'; out[6] = 'U'; out[7] = 'M';
        out[8] = '=';
        out[9]  = hex[(h >>> 28) & 0xF];
        out[10] = hex[(h >>> 24) & 0xF];
        out[11] = hex[(h >>> 20) & 0xF];
        out[12] = hex[(h >>> 16) & 0xF];
        out[13] = hex[(h >>> 12) & 0xF];
        out[14] = hex[(h >>> 8) & 0xF];
        out[15] = hex[(h >>> 4) & 0xF];
        out[16] = hex[h & 0xF];
        out[17] = '\n';
        System.out.write(out, 0, 18);
        System.out.flush();
    }
}
