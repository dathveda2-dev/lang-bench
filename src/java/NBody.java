import java.util.Locale;
import jdk.incubator.vector.DoubleVector;
import jdk.incubator.vector.VectorOperators;
import jdk.incubator.vector.VectorShuffle;
import jdk.incubator.vector.VectorSpecies;

public final class NBody {
    private static final VectorSpecies<Double> SP = DoubleVector.SPECIES_256;
    private static final VectorShuffle<Double> SHUF_A1 = VectorShuffle.fromValues(SP, 0, 0, 0, 1); // (1,1,1,2)
    private static final VectorShuffle<Double> SHUF_B1 = VectorShuffle.fromValues(SP, 1, 2, 3, 2); // (2,3,4,3)
    private static final VectorShuffle<Double> SHUF_A2 = VectorShuffle.fromValues(SP, 1, 2, 0, 0); // (2,3,1,1)
    private static final VectorShuffle<Double> SHUF_B2 = VectorShuffle.fromValues(SP, 3, 3, 1, 1); // (4,4,2,2)

    private static final int NBODIES = 5;
    private static final double SOLAR_MASS = 4.0 * 3.141592653589793 * 3.141592653589793;
    private static final double DAYS_PER_YEAR = 365.24;

    private static final class Bodies {
        final double[] x = new double[8];
        final double[] y = new double[8];
        final double[] z = new double[8];
        final double[] vx = new double[8];
        final double[] vy = new double[8];
        final double[] vz = new double[8];
        final double[] mass = new double[8];
    }

    private static void initBodies(Bodies b) {
        b.x[0] = 0.0; b.y[0] = 0.0; b.z[0] = 0.0;
        b.vx[0] = 0.0; b.vy[0] = 0.0; b.vz[0] = 0.0;
        b.mass[0] = SOLAR_MASS;

        // Jupiter
        b.x[1] = 4.84143144246472090e+00;
        b.y[1] = -1.16032004402742839e+00;
        b.z[1] = -1.03622044471123109e-01;
        b.vx[1] = 1.66007664274403694e-03 * DAYS_PER_YEAR;
        b.vy[1] = 7.69901118419740425e-03 * DAYS_PER_YEAR;
        b.vz[1] = -6.90460016972063023e-05 * DAYS_PER_YEAR;
        b.mass[1] = 9.54791938424326609e-04 * SOLAR_MASS;

        // Saturn
        b.x[2] = 8.34336671824457987e+00;
        b.y[2] = 4.12479856412430479e+00;
        b.z[2] = -4.03523417114321381e-01;
        b.vx[2] = -2.76742510726862411e-03 * DAYS_PER_YEAR;
        b.vy[2] = 4.99852801234917238e-03 * DAYS_PER_YEAR;
        b.vz[2] = 2.30417297573763929e-05 * DAYS_PER_YEAR;
        b.mass[2] = 2.85885980666130812e-04 * SOLAR_MASS;

        // Uranus
        b.x[3] = 1.28943695621391310e+01;
        b.y[3] = -1.51111514016986312e+01;
        b.z[3] = -2.23307578892655734e-01;
        b.vx[3] = 2.96460137564761618e-03 * DAYS_PER_YEAR;
        b.vy[3] = 2.37847173959480950e-03 * DAYS_PER_YEAR;
        b.vz[3] = -2.96589568540237556e-05 * DAYS_PER_YEAR;
        b.mass[3] = 4.36624404335156298e-05 * SOLAR_MASS;

        // Neptune
        b.x[4] = 1.53796971148509165e+01;
        b.y[4] = -2.59193146099879641e+01;
        b.z[4] = 1.79258772950371181e-01;
        b.vx[4] = 2.68067772490389322e-03 * DAYS_PER_YEAR;
        b.vy[4] = 1.62824170038242295e-03 * DAYS_PER_YEAR;
        b.vz[4] = -9.51592254519715870e-05 * DAYS_PER_YEAR;
        b.mass[4] = 5.15138902046611451e-05 * SOLAR_MASS;

        double px = 0.0, py = 0.0, pz = 0.0;
        for (int i = 0; i < NBODIES; i++) {
            px += b.vx[i] * b.mass[i];
            py += b.vy[i] * b.mass[i];
            pz += b.vz[i] * b.mass[i];
        }
        b.vx[0] = -px / SOLAR_MASS;
        b.vy[0] = -py / SOLAR_MASS;
        b.vz[0] = -pz / SOLAR_MASS;
    }

    private static double energy(Bodies b) {
        double e = 0.0;
        for (int i = 0; i < NBODIES; i++) {
            e += 0.5 * b.mass[i] * (b.vx[i] * b.vx[i] + b.vy[i] * b.vy[i] + b.vz[i] * b.vz[i]);
            for (int j = i + 1; j < NBODIES; j++) {
                double dx = b.x[i] - b.x[j];
                double dy = b.y[i] - b.y[j];
                double dz = b.z[i] - b.z[j];
                e -= (b.mass[i] * b.mass[j]) / Math.sqrt(dx * dx + dy * dy + dz * dz);
            }
        }
        return e;
    }

    private static void advance(Bodies b, long steps) {
        final DoubleVector vdt = DoubleVector.broadcast(SP, 0.01);

        double x0 = b.x[0], y0 = b.y[0], z0 = b.z[0];
        double vx0 = b.vx[0], vy0 = b.vy[0], vz0 = b.vz[0];
        final double m0 = b.mass[0], m1 = b.mass[1], m2 = b.mass[2], m3 = b.mass[3], m4 = b.mass[4];

        // Planets 1..4 resident in 256-bit AVX2 registers
        DoubleVector px = DoubleVector.fromArray(SP, b.x, 1);
        DoubleVector py = DoubleVector.fromArray(SP, b.y, 1);
        DoubleVector pz = DoubleVector.fromArray(SP, b.z, 1);
        DoubleVector pvx = DoubleVector.fromArray(SP, b.vx, 1);
        DoubleVector pvy = DoubleVector.fromArray(SP, b.vy, 1);
        DoubleVector pvz = DoubleVector.fromArray(SP, b.vz, 1);
        final DoubleVector pm = DoubleVector.fromArray(SP, b.mass, 1);
        final DoubleVector vm0 = DoubleVector.broadcast(SP, m0);

        final double[] f1x = new double[4], f1y = new double[4], f1z = new double[4];
        final double[] f2x = new double[4], f2y = new double[4], f2z = new double[4];
        final double[] tvx = new double[4], tvy = new double[4], tvz = new double[4];

        for (long step = 0; step < steps; step++) {
            // Sun vs planets 1..4 (pure register SIMD, zero memory traffic)
            DoubleVector dx0 = DoubleVector.broadcast(SP, x0).sub(px);
            DoubleVector dy0 = DoubleVector.broadcast(SP, y0).sub(py);
            DoubleVector dz0 = DoubleVector.broadcast(SP, z0).sub(pz);
            DoubleVector d2_0 = dx0.fma(dx0, dy0.fma(dy0, dz0.mul(dz0)));

            // Planet-planet pairs: (1-2, 1-3, 1-4, 2-3)
            DoubleVector dx1 = px.rearrange(SHUF_A1).sub(px.rearrange(SHUF_B1));
            DoubleVector dy1 = py.rearrange(SHUF_A1).sub(py.rearrange(SHUF_B1));
            DoubleVector dz1 = pz.rearrange(SHUF_A1).sub(pz.rearrange(SHUF_B1));
            DoubleVector d2_1 = dx1.fma(dx1, dy1.fma(dy1, dz1.mul(dz1)));

            // Planet-planet pairs: (2-4, 3-4, pad 1-2, pad 1-2)
            DoubleVector dx2 = px.rearrange(SHUF_A2).sub(px.rearrange(SHUF_B2));
            DoubleVector dy2 = py.rearrange(SHUF_A2).sub(py.rearrange(SHUF_B2));
            DoubleVector dz2 = pz.rearrange(SHUF_A2).sub(pz.rearrange(SHUF_B2));
            DoubleVector d2_2 = dx2.fma(dx2, dy2.fma(dy2, dz2.mul(dz2)));

            // 3 independent pipelined vsqrtpd + vdivpd
            DoubleVector r0 = d2_0.sqrt();
            DoubleVector r1 = d2_1.sqrt();
            DoubleVector r2 = d2_2.sqrt();
            DoubleVector mg0 = vdt.div(d2_0.mul(r0));
            DoubleVector mg1 = vdt.div(d2_1.mul(r1));
            DoubleVector mg2 = vdt.div(d2_2.mul(r2));

            // Sun <-> Planet velocity updates purely in SIMD
            DoubleVector sm0 = pm.mul(mg0);
            vx0 -= dx0.mul(sm0).reduceLanes(VectorOperators.ADD);
            vy0 -= dy0.mul(sm0).reduceLanes(VectorOperators.ADD);
            vz0 -= dz0.mul(sm0).reduceLanes(VectorOperators.ADD);
            DoubleVector pm0 = vm0.mul(mg0);
            pvx = dx0.fma(pm0, pvx);
            pvy = dy0.fma(pm0, pvy);
            pvz = dz0.fma(pm0, pvz);

            // Pre-multiply delta * mag in SIMD for the 6 planet-planet pairs
            dx1.mul(mg1).intoArray(f1x, 0);
            dy1.mul(mg1).intoArray(f1y, 0);
            dz1.mul(mg1).intoArray(f1z, 0);
            dx2.mul(mg2).intoArray(f2x, 0);
            dy2.mul(mg2).intoArray(f2y, 0);
            dz2.mul(mg2).intoArray(f2z, 0);

            pvx.intoArray(tvx, 0);
            pvy.intoArray(tvy, 0);
            pvz.intoArray(tvz, 0);

            double vx1 = tvx[0], vx2 = tvx[1], vx3 = tvx[2], vx4 = tvx[3];
            double vy1 = tvy[0], vy2 = tvy[1], vy3 = tvy[2], vy4 = tvy[3];
            double vz1 = tvz[0], vz2 = tvz[1], vz3 = tvz[2], vz4 = tvz[3];

            // (1,2), (1,3), (1,4), (2,3), (2,4), (3,4)
            vx1 -= f1x[0] * m2; vy1 -= f1y[0] * m2; vz1 -= f1z[0] * m2;
            vx2 += f1x[0] * m1; vy2 += f1y[0] * m1; vz2 += f1z[0] * m1;

            vx1 -= f1x[1] * m3; vy1 -= f1y[1] * m3; vz1 -= f1z[1] * m3;
            vx3 += f1x[1] * m1; vy3 += f1y[1] * m1; vz3 += f1z[1] * m1;

            vx1 -= f1x[2] * m4; vy1 -= f1y[2] * m4; vz1 -= f1z[2] * m4;
            vx4 += f1x[2] * m1; vy4 += f1y[2] * m1; vz4 += f1z[2] * m1;

            vx2 -= f1x[3] * m3; vy2 -= f1y[3] * m3; vz2 -= f1z[3] * m3;
            vx3 += f1x[3] * m2; vy3 += f1y[3] * m2; vz3 += f1z[3] * m2;

            vx2 -= f2x[0] * m4; vy2 -= f2y[0] * m4; vz2 -= f2z[0] * m4;
            vx4 += f2x[0] * m2; vy4 += f2y[0] * m2; vz4 += f2z[0] * m2;

            vx3 -= f2x[1] * m4; vy3 -= f2y[1] * m4; vz3 -= f2z[1] * m4;
            vx4 += f2x[1] * m3; vy4 += f2y[1] * m3; vz4 += f2z[1] * m3;

            tvx[0] = vx1; tvx[1] = vx2; tvx[2] = vx3; tvx[3] = vx4;
            tvy[0] = vy1; tvy[1] = vy2; tvy[2] = vy3; tvy[3] = vy4;
            tvz[0] = vz1; tvz[1] = vz2; tvz[2] = vz3; tvz[3] = vz4;
            pvx = DoubleVector.fromArray(SP, tvx, 0);
            pvy = DoubleVector.fromArray(SP, tvy, 0);
            pvz = DoubleVector.fromArray(SP, tvz, 0);

            x0 += 0.01 * vx0; y0 += 0.01 * vy0; z0 += 0.01 * vz0;
            px = vdt.fma(pvx, px);
            py = vdt.fma(pvy, py);
            pz = vdt.fma(pvz, pz);
        }

        b.x[0] = x0; b.y[0] = y0; b.z[0] = z0;
        b.vx[0] = vx0; b.vy[0] = vy0; b.vz[0] = vz0;
        px.intoArray(b.x, 1); py.intoArray(b.y, 1); pz.intoArray(b.z, 1);
        pvx.intoArray(b.vx, 1); pvy.intoArray(b.vy, 1); pvz.intoArray(b.vz, 1);
    }

    public static void main(String[] args) {
        int warmup = 2, iters = 7;
        long steps = 50000000L;
        for (int i = 0; i < args.length; i++) {
            if ("--warmup".equals(args[i]) && i + 1 < args.length) warmup = Integer.parseInt(args[++i]);
            else if ("--iters".equals(args[i]) && i + 1 < args.length) iters = Integer.parseInt(args[++i]);
            else if ("--steps".equals(args[i]) && i + 1 < args.length) steps = Long.parseLong(args[++i]);
        }

        long[] wNs = new long[warmup];
        long[] iNs = new long[iters];
        double e0 = 0.0, e1 = 0.0;
        Bodies b = new Bodies();

        for (int w = 0; w < warmup; w++) {
            initBodies(b);
            long t0 = System.nanoTime();
            advance(b, steps);
            wNs[w] = System.nanoTime() - t0;
            e1 = energy(b);
        }
        for (int it = 0; it < iters; it++) {
            initBodies(b);
            e0 = energy(b);
            long t0 = System.nanoTime();
            advance(b, steps);
            iNs[it] = System.nanoTime() - t0;
            e1 = energy(b);
        }

        String chk = String.format(Locale.ROOT, "%.9f %.9f", e0, e1);
        BenchUtil.printTimings(chk, wNs, warmup, iNs, iters);
    }
}
