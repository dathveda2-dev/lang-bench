const std = @import("std");
const common = @import("common.zig");

const NBODIES = 5;
const SOLAR_MASS: f64 = 4.0 * 3.141592653589793 * 3.141592653589793;
const DAYS_PER_YEAR: f64 = 365.24;

const V4d = @Vector(4, f64);
const V4f = @Vector(4, f32);

const Bodies = struct {
    x: [8]f64,
    y: [8]f64,
    z: [8]f64,
    vx: [8]f64,
    vy: [8]f64,
    vz: [8]f64,
    mass: [8]f64,
};

fn initBodies() Bodies {
    var b: Bodies = std.mem.zeroes(Bodies);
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

    var px: f64 = 0.0;
    var py: f64 = 0.0;
    var pz: f64 = 0.0;
    for (0..NBODIES) |i| {
        px += b.vx[i] * b.mass[i];
        py += b.vy[i] * b.mass[i];
        pz += b.vz[i] * b.mass[i];
    }
    b.vx[0] = -px / SOLAR_MASS;
    b.vy[0] = -py / SOLAR_MASS;
    b.vz[0] = -pz / SOLAR_MASS;
    return b;
}

fn energy(b: *const Bodies) f64 {
    var e: f64 = 0.0;
    for (0..NBODIES) |i| {
        e += 0.5 * b.mass[i] * (b.vx[i] * b.vx[i] + b.vy[i] * b.vy[i] + b.vz[i] * b.vz[i]);
        var j: usize = i + 1;
        while (j < NBODIES) : (j += 1) {
            const dx = b.x[i] - b.x[j];
            const dy = b.y[i] - b.y[j];
            const dz = b.z[i] - b.z[j];
            e -= (b.mass[i] * b.mass[j]) / @sqrt(dx * dx + dy * dy + dz * dz);
        }
    }
    return e;
}

inline fn rsqrtPs(v: V4f) V4f {
    return asm ("vrsqrtps %[in], %[out]"
        : [out] "=x" (-> V4f),
        : [in] "x" (v),
    );
}

inline fn computeMag4(vx: V4d, vy: V4d, vz: V4d) V4d {
    const vdt: V4d = @splat(0.01);
    const vhalf: V4d = @splat(0.5);
    const vthree_half: V4d = @splat(1.5);

    const d2 = @mulAdd(V4d, vx, vx, @mulAdd(V4d, vy, vy, vz * vz));
    const d2_f32: V4f = @floatCast(d2);
    var r: V4d = @floatCast(rsqrtPs(d2_f32));
    const neg_half_d2 = -(vhalf * d2);
    r = r * @mulAdd(V4d, neg_half_d2, r * r, vthree_half);
    r = r * @mulAdd(V4d, neg_half_d2, r * r, vthree_half);
    return vdt * ((r * r) * r);
}

noinline fn advanceSimd(b: *Bodies, steps: i64) void {
    var x0 = b.x[0];
    var y0 = b.y[0];
    var z0 = b.z[0];
    var x1 = b.x[1];
    var y1 = b.y[1];
    var z1 = b.z[1];
    var x2 = b.x[2];
    var y2 = b.y[2];
    var z2 = b.z[2];
    var x3 = b.x[3];
    var y3 = b.y[3];
    var z3 = b.z[3];
    var x4 = b.x[4];
    var y4 = b.y[4];
    var z4 = b.z[4];

    var vx0 = b.vx[0];
    var vy0 = b.vy[0];
    var vz0 = b.vz[0];
    var vx1 = b.vx[1];
    var vy1 = b.vy[1];
    var vz1 = b.vz[1];
    var vx2 = b.vx[2];
    var vy2 = b.vy[2];
    var vz2 = b.vz[2];
    var vx3 = b.vx[3];
    var vy3 = b.vy[3];
    var vz3 = b.vz[3];
    var vx4 = b.vx[4];
    var vy4 = b.vy[4];
    var vz4 = b.vz[4];

    const m0 = b.mass[0];
    const m1 = b.mass[1];
    const m2 = b.mass[2];
    const m3 = b.mass[3];
    const m4 = b.mass[4];

    var step: i64 = 0;
    while (step < steps) : (step += 1) {
        const dx0 = x0 - x1;
        const dy0 = y0 - y1;
        const dz0 = z0 - z1;
        const dx1 = x0 - x2;
        const dy1 = y0 - y2;
        const dz1 = z0 - z2;
        const dx2 = x0 - x3;
        const dy2 = y0 - y3;
        const dz2 = z0 - z3;
        const dx3 = x0 - x4;
        const dy3 = y0 - y4;
        const dz3 = z0 - z4;

        const dx4 = x1 - x2;
        const dy4 = y1 - y2;
        const dz4 = z1 - z2;
        const dx5 = x1 - x3;
        const dy5 = y1 - y3;
        const dz5 = z1 - z3;
        const dx6 = x1 - x4;
        const dy6 = y1 - y4;
        const dz6 = z1 - z4;
        const dx7 = x2 - x3;
        const dy7 = y2 - y3;
        const dz7 = z2 - z3;

        const dx8 = x2 - x4;
        const dy8 = y2 - y4;
        const dz8 = z2 - z4;
        const dx9 = x3 - x4;
        const dy9 = y3 - y4;
        const dz9 = z3 - z4;

        const mag0 = computeMag4(.{ dx0, dx1, dx2, dx3 }, .{ dy0, dy1, dy2, dy3 }, .{ dz0, dz1, dz2, dz3 });
        const mag1 = computeMag4(.{ dx4, dx5, dx6, dx7 }, .{ dy4, dy5, dy6, dy7 }, .{ dz4, dz5, dz6, dz7 });
        const mag2 = computeMag4(.{ dx8, dx9, 1.0, 1.0 }, .{ dy8, dy9, 1.0, 1.0 }, .{ dz8, dz9, 1.0, 1.0 });

        var s: f64 = undefined;
        s = mag0[0];
        vx0 -= dx0 * m1 * s;
        vy0 -= dy0 * m1 * s;
        vz0 -= dz0 * m1 * s;
        vx1 += dx0 * m0 * s;
        vy1 += dy0 * m0 * s;
        vz1 += dz0 * m0 * s;

        s = mag0[1];
        vx0 -= dx1 * m2 * s;
        vy0 -= dy1 * m2 * s;
        vz0 -= dz1 * m2 * s;
        vx2 += dx1 * m0 * s;
        vy2 += dy1 * m0 * s;
        vz2 += dz1 * m0 * s;

        s = mag0[2];
        vx0 -= dx2 * m3 * s;
        vy0 -= dy2 * m3 * s;
        vz0 -= dz2 * m3 * s;
        vx3 += dx2 * m0 * s;
        vy3 += dy2 * m0 * s;
        vz3 += dz2 * m0 * s;

        s = mag0[3];
        vx0 -= dx3 * m4 * s;
        vy0 -= dy3 * m4 * s;
        vz0 -= dz3 * m4 * s;
        vx4 += dx3 * m0 * s;
        vy4 += dy3 * m0 * s;
        vz4 += dz3 * m0 * s;

        s = mag1[0];
        vx1 -= dx4 * m2 * s;
        vy1 -= dy4 * m2 * s;
        vz1 -= dz4 * m2 * s;
        vx2 += dx4 * m1 * s;
        vy2 += dy4 * m1 * s;
        vz2 += dz4 * m1 * s;

        s = mag1[1];
        vx1 -= dx5 * m3 * s;
        vy1 -= dy5 * m3 * s;
        vz1 -= dz5 * m3 * s;
        vx3 += dx5 * m1 * s;
        vy3 += dy5 * m1 * s;
        vz3 += dz5 * m1 * s;

        s = mag1[2];
        vx1 -= dx6 * m4 * s;
        vy1 -= dy6 * m4 * s;
        vz1 -= dz6 * m4 * s;
        vx4 += dx6 * m1 * s;
        vy4 += dy6 * m1 * s;
        vz4 += dz6 * m1 * s;

        s = mag1[3];
        vx2 -= dx7 * m3 * s;
        vy2 -= dy7 * m3 * s;
        vz2 -= dz7 * m3 * s;
        vx3 += dx7 * m2 * s;
        vy3 += dy7 * m2 * s;
        vz3 += dz7 * m2 * s;

        s = mag2[0];
        vx2 -= dx8 * m4 * s;
        vy2 -= dy8 * m4 * s;
        vz2 -= dz8 * m4 * s;
        vx4 += dx8 * m2 * s;
        vy4 += dy8 * m2 * s;
        vz4 += dz8 * m2 * s;

        s = mag2[1];
        vx3 -= dx9 * m4 * s;
        vy3 -= dy9 * m4 * s;
        vz3 -= dz9 * m4 * s;
        vx4 += dx9 * m3 * s;
        vy4 += dy9 * m3 * s;
        vz4 += dz9 * m3 * s;

        x0 += 0.01 * vx0;
        y0 += 0.01 * vy0;
        z0 += 0.01 * vz0;
        x1 += 0.01 * vx1;
        y1 += 0.01 * vy1;
        z1 += 0.01 * vz1;
        x2 += 0.01 * vx2;
        y2 += 0.01 * vy2;
        z2 += 0.01 * vz2;
        x3 += 0.01 * vx3;
        y3 += 0.01 * vy3;
        z3 += 0.01 * vz3;
        x4 += 0.01 * vx4;
        y4 += 0.01 * vy4;
        z4 += 0.01 * vz4;
    }

    b.x[0] = x0;
    b.y[0] = y0;
    b.z[0] = z0;
    b.vx[0] = vx0;
    b.vy[0] = vy0;
    b.vz[0] = vz0;
    b.x[1] = x1;
    b.y[1] = y1;
    b.z[1] = z1;
    b.vx[1] = vx1;
    b.vy[1] = vy1;
    b.vz[1] = vz1;
    b.x[2] = x2;
    b.y[2] = y2;
    b.z[2] = z2;
    b.vx[2] = vx2;
    b.vy[2] = vy2;
    b.vz[2] = vz2;
    b.x[3] = x3;
    b.y[3] = y3;
    b.z[3] = z3;
    b.vx[3] = vx3;
    b.vy[3] = vy3;
    b.vz[3] = vz3;
    b.x[4] = x4;
    b.y[4] = y4;
    b.z[4] = z4;
    b.vx[4] = vx4;
    b.vy[4] = vy4;
    b.vz[4] = vz4;
}

pub fn main(init: std.process.Init.Minimal) void {
    var warmup: usize = 2;
    var iters: usize = 7;
    var steps: i64 = 50_000_000;

    const args = init.args.vector;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = common.argSlice(args[i]);
        if (std.mem.eql(u8, a, "--warmup") and i + 1 < args.len) {
            i += 1;
            warmup = common.parseIntOr(usize, common.argSlice(args[i]), warmup);
        } else if (std.mem.eql(u8, a, "--iters") and i + 1 < args.len) {
            i += 1;
            iters = common.parseIntOr(usize, common.argSlice(args[i]), iters);
        } else if (std.mem.eql(u8, a, "--steps") and i + 1 < args.len) {
            i += 1;
            steps = common.parseIntOr(i64, common.argSlice(args[i]), steps);
        }
    }

    var w_ns: [64]u64 = undefined;
    var i_ns: [64]u64 = undefined;
    var e0: f64 = 0.0;
    var e1: f64 = 0.0;

    for (0..warmup) |w| {
        var b = initBodies();
        const t0 = common.nowNs();
        advanceSimd(&b, steps);
        w_ns[w] = common.nowNs() - t0;
        e1 = energy(&b);
    }
    for (0..iters) |it| {
        var b = initBodies();
        e0 = energy(&b);
        const t0 = common.nowNs();
        advanceSimd(&b, steps);
        i_ns[it] = common.nowNs() - t0;
        e1 = energy(&b);
    }

    var chk_buf: [128]u8 = undefined;
    const chk = std.fmt.bufPrint(&chk_buf, "{d:.9} {d:.9}", .{ e0, e1 }) catch unreachable;
    common.printTimings(chk, w_ns[0..warmup], i_ns[0..iters]);
}
