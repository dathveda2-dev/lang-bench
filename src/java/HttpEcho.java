import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class HttpEcho {
    private static final byte[] RESP_PREFIX = (
        "HTTP/1.1 200 OK\r\n" +
        "Content-Type: application/json\r\n" +
        "Connection: keep-alive\r\n" +
        "Content-Length: "
    ).getBytes(StandardCharsets.US_ASCII);

    private static final byte[] BODY_P1 = "{\"seq\":".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] BODY_P2 = ",\"val\":".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] BODY_P3 = ",\"ok\":true}".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] CL_LOWER = "content-length:".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] KEY_SEQ = "\"seq\"".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] KEY_VAL = "\"val\"".getBytes(StandardCharsets.US_ASCII);

    private static volatile boolean running = true;

    private static int findHeaderEnd(byte[] buf, int len) {
        int lim = len - 3;
        for (int i = 0; i < lim; i++) {
            if (buf[i] == '\r' && buf[i + 1] == '\n' && buf[i + 2] == '\r' && buf[i + 3] == '\n') {
                return i;
            }
        }
        return -1;
    }

    private static int parseContentLength(byte[] buf, int hdrEnd) {
        int p = 0;
        while (p < hdrEnd) {
            byte b0 = buf[p];
            if ((b0 == 'C' || b0 == 'c') && p + 15 <= hdrEnd) {
                boolean match = true;
                for (int j = 1; j < 15; j++) {
                    byte c = buf[p + j];
                    if (c >= 'A' && c <= 'Z') c = (byte) (c + 32);
                    if (c != CL_LOWER[j]) {
                        match = false;
                        break;
                    }
                }
                if (match) {
                    int q = p + 15;
                    while (q < hdrEnd && (buf[q] == ' ' || buf[q] == '\t')) q++;
                    int v = 0;
                    while (q < hdrEnd) {
                        int d = buf[q] - '0';
                        if (d < 0 || d > 9) break;
                        v = v * 10 + d;
                        q++;
                    }
                    return v;
                }
            }
            while (p < hdrEnd && !(buf[p] == '\r' && p + 1 < hdrEnd && buf[p + 1] == '\n')) {
                p++;
            }
            p += 2;
        }
        return 0;
    }

    private static long parseU64Field(byte[] buf, int off, int len, byte[] key) {
        int end = off + len;
        int klen = key.length;
        int lim = end - klen;
        for (int p = off; p < lim; p++) {
            if (buf[p] == '"') {
                boolean match = true;
                for (int j = 1; j < klen; j++) {
                    if (buf[p + j] != key[j]) {
                        match = false;
                        break;
                    }
                }
                if (match) {
                    int q = p + klen;
                    while (q < end && (buf[q] == ' ' || buf[q] == ':' || buf[q] == '\t')) q++;
                    long v = 0L;
                    while (q < end) {
                        int d = buf[q] - '0';
                        if (d < 0 || d > 9) break;
                        v = v * 10L + d;
                        q++;
                    }
                    return v;
                }
            }
        }
        return 0L;
    }

    private static int writeU64(long v, byte[] dst, int pos, byte[] tmp) {
        int n = 0;
        long x = v;
        do {
            tmp[n++] = (byte) ('0' + (int) (x % 10L));
            x /= 10L;
        } while (x != 0L);
        for (int i = 0; i < n; i++) {
            dst[pos + i] = tmp[n - 1 - i];
        }
        return pos + n;
    }

    private static void handleConn(Socket sock) {
        final byte[] rbuf = new byte[2048];
        final byte[] bodyBuf = new byte[128];
        final byte[] wbuf = new byte[512];
        final byte[] numTmp = new byte[24];
        System.arraycopy(RESP_PREFIX, 0, wbuf, 0, RESP_PREFIX.length);
        final int prefixLen = RESP_PREFIX.length;

        try (Socket s = sock) {
            s.setTcpNoDelay(true);
            InputStream in = s.getInputStream();
            OutputStream out = s.getOutputStream();
            int rlen = 0;

            while (running) {
                int n = in.read(rbuf, rlen, rbuf.length - rlen);
                if (n <= 0) break;
                rlen += n;

                while (rlen > 0) {
                    int hdrEnd = findHeaderEnd(rbuf, rlen);
                    if (hdrEnd < 0) break;
                    int cl = parseContentLength(rbuf, hdrEnd);
                    int hdrLen = hdrEnd + 4;
                    int totalLen = hdrLen + cl;
                    if (rlen < totalLen) break;

                    long seq = parseU64Field(rbuf, hdrLen, cl, KEY_SEQ);
                    long val = parseU64Field(rbuf, hdrLen, cl, KEY_VAL);

                    int bp = 0;
                    System.arraycopy(BODY_P1, 0, bodyBuf, bp, BODY_P1.length); bp += BODY_P1.length;
                    bp = writeU64(seq, bodyBuf, bp, numTmp);
                    System.arraycopy(BODY_P2, 0, bodyBuf, bp, BODY_P2.length); bp += BODY_P2.length;
                    bp = writeU64(val << 1, bodyBuf, bp, numTmp);
                    System.arraycopy(BODY_P3, 0, bodyBuf, bp, BODY_P3.length); bp += BODY_P3.length;

                    int wp = prefixLen;
                    wp = writeU64(bp, wbuf, wp, numTmp);
                    wbuf[wp++] = '\r';
                    wbuf[wp++] = '\n';
                    wbuf[wp++] = '\r';
                    wbuf[wp++] = '\n';
                    System.arraycopy(bodyBuf, 0, wbuf, wp, bp);
                    wp += bp;

                    out.write(wbuf, 0, wp);

                    int rem = rlen - totalLen;
                    if (rem > 0) {
                        System.arraycopy(rbuf, totalLen, rbuf, 0, rem);
                    }
                    rlen = rem;
                }
            }
        } catch (IOException ignored) {
            // Connection closed or reset
        }
    }

    public static void main(String[] args) throws Exception {
        int port = 18080;
        int threads = 12;
        for (int i = 0; i < args.length; i++) {
            if ("--port".equals(args[i]) && i + 1 < args.length) port = Integer.parseInt(args[++i]);
            else if ("--threads".equals(args[i]) && i + 1 < args.length) threads = Integer.parseInt(args[++i]);
        }

        System.setProperty("jdk.virtualThreadScheduler.parallelism", Integer.toString(threads));

        ServerSocket server = new ServerSocket();
        server.setReuseAddress(true);
        server.bind(new InetSocketAddress("127.0.0.1", port), 4096);

        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            running = false;
            try {
                server.close();
            } catch (IOException ignored) {
            }
        }));

        ExecutorService exec = Executors.newVirtualThreadPerTaskExecutor();
        System.out.println("READY " + port);
        System.out.flush();

        try {
            while (running) {
                Socket client = server.accept();
                exec.execute(() -> handleConn(client));
            }
        } catch (IOException ignored) {
            // Server socket closed on shutdown
        } finally {
            try {
                server.close();
            } catch (IOException ignored) {
            }
        }
    }
}
