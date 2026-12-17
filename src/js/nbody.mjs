import { nowNs, parseFlags, printTimings } from './common.mjs';

const PI = 3.141592653589793;
const SOLAR_MASS = 4.0 * PI * PI;
const DAYS_PER_YEAR = 365.24;

function initBodies() {
  const x = new Float64Array(5);
  const y = new Float64Array(5);
  const z = new Float64Array(5);
  const vx = new Float64Array(5);
  const vy = new Float64Array(5);
  const vz = new Float64Array(5);
  const mass = new Float64Array(5);

  mass[0] = SOLAR_MASS;
  x[1] = 4.84143144246472090e+00;  y[1] = -1.16032004402742839e+00; z[1] = -1.03622044471123109e-01;
  vx[1] = 1.66007664274403694e-03 * DAYS_PER_YEAR;
  vy[1] = 7.69901118419740425e-03 * DAYS_PER_YEAR;
  vz[1] = -6.90460016972063023e-05 * DAYS_PER_YEAR;
  mass[1] = 9.54791938424326609e-04 * SOLAR_MASS;

  x[2] = 8.34336671824457987e+00;  y[2] = 4.12479856412430479e+00;  z[2] = -4.03523417114321381e-01;
  vx[2] = -2.76742510726862411e-03 * DAYS_PER_YEAR;
  vy[2] = 4.99852801234917238e-03 * DAYS_PER_YEAR;
  vz[2] = 2.30417297573763929e-05 * DAYS_PER_YEAR;
  mass[2] = 2.85885980666130812e-04 * SOLAR_MASS;

  x[3] = 1.28943695621391310e+01;  y[3] = -1.51111514016986312e+01; z[3] = -2.23307578892655734e-01;
  vx[3] = 2.96460137564761618e-03 * DAYS_PER_YEAR;
  vy[3] = 2.37847173959480950e-03 * DAYS_PER_YEAR;
  vz[3] = -2.96589568540237556e-05 * DAYS_PER_YEAR;
  mass[3] = 4.36624404335156298e-05 * SOLAR_MASS;

  x[4] = 1.53796971148509165e+01;  y[4] = -2.59193146099879641e+01; z[4] = 1.79258772950371181e-01;
  vx[4] = 2.68067772490389322e-03 * DAYS_PER_YEAR;
  vy[4] = 1.62824170038242295e-03 * DAYS_PER_YEAR;
  vz[4] = -9.51592254519715870e-05 * DAYS_PER_YEAR;
  mass[4] = 5.15138902046611451e-05 * SOLAR_MASS;

  let px = 0, py = 0, pz = 0;
  for (let i = 0; i < 5; i++) {
    px += vx[i] * mass[i];
    py += vy[i] * mass[i];
    pz += vz[i] * mass[i];
  }
  vx[0] = -px / SOLAR_MASS;
  vy[0] = -py / SOLAR_MASS;
  vz[0] = -pz / SOLAR_MASS;
  return { x, y, z, vx, vy, vz, mass };
}

function energy(b) {
  const { x, y, z, vx, vy, vz, mass } = b;
  let e = 0.0;
  for (let i = 0; i < 5; i++) {
    e += 0.5 * mass[i] * (vx[i] * vx[i] + vy[i] * vy[i] + vz[i] * vz[i]);
    for (let j = i + 1; j < 5; j++) {
      const dx = x[i] - x[j], dy = y[i] - y[j], dz = z[i] - z[j];
      e -= (mass[i] * mass[j]) / Math.sqrt(dx * dx + dy * dy + dz * dz);
    }
  }
  return e;
}

function advance(b, steps) {
  let x0 = b.x[0], y0 = b.y[0], z0 = b.z[0];
  let x1 = b.x[1], y1 = b.y[1], z1 = b.z[1];
  let x2 = b.x[2], y2 = b.y[2], z2 = b.z[2];
  let x3 = b.x[3], y3 = b.y[3], z3 = b.z[3];
  let x4 = b.x[4], y4 = b.y[4], z4 = b.z[4];
  let vx0 = b.vx[0], vy0 = b.vy[0], vz0 = b.vz[0];
  let vx1 = b.vx[1], vy1 = b.vy[1], vz1 = b.vz[1];
  let vx2 = b.vx[2], vy2 = b.vy[2], vz2 = b.vz[2];
  let vx3 = b.vx[3], vy3 = b.vy[3], vz3 = b.vz[3];
  let vx4 = b.vx[4], vy4 = b.vy[4], vz4 = b.vz[4];
  const m0 = b.mass[0], m1 = b.mass[1], m2 = b.mass[2], m3 = b.mass[3], m4 = b.mass[4];

  for (let s = 0; s < steps; s++) {
    let dx, dy, dz, d2, mag;
    dx = x0 - x1; dy = y0 - y1; dz = z0 - z1; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx0 -= dx*m1*mag; vy0 -= dy*m1*mag; vz0 -= dz*m1*mag; vx1 += dx*m0*mag; vy1 += dy*m0*mag; vz1 += dz*m0*mag;
    dx = x0 - x2; dy = y0 - y2; dz = z0 - z2; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx0 -= dx*m2*mag; vy0 -= dy*m2*mag; vz0 -= dz*m2*mag; vx2 += dx*m0*mag; vy2 += dy*m0*mag; vz2 += dz*m0*mag;
    dx = x0 - x3; dy = y0 - y3; dz = z0 - z3; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx0 -= dx*m3*mag; vy0 -= dy*m3*mag; vz0 -= dz*m3*mag; vx3 += dx*m0*mag; vy3 += dy*m0*mag; vz3 += dz*m0*mag;
    dx = x0 - x4; dy = y0 - y4; dz = z0 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx0 -= dx*m4*mag; vy0 -= dy*m4*mag; vz0 -= dz*m4*mag; vx4 += dx*m0*mag; vy4 += dy*m0*mag; vz4 += dz*m0*mag;
    dx = x1 - x2; dy = y1 - y2; dz = z1 - z2; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx1 -= dx*m2*mag; vy1 -= dy*m2*mag; vz1 -= dz*m2*mag; vx2 += dx*m1*mag; vy2 += dy*m1*mag; vz2 += dz*m1*mag;
    dx = x1 - x3; dy = y1 - y3; dz = z1 - z3; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx1 -= dx*m3*mag; vy1 -= dy*m3*mag; vz1 -= dz*m3*mag; vx3 += dx*m1*mag; vy3 += dy*m1*mag; vz3 += dz*m1*mag;
    dx = x1 - x4; dy = y1 - y4; dz = z1 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx1 -= dx*m4*mag; vy1 -= dy*m4*mag; vz1 -= dz*m4*mag; vx4 += dx*m1*mag; vy4 += dy*m1*mag; vz4 += dz*m1*mag;
    dx = x2 - x3; dy = y2 - y3; dz = z2 - z3; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx2 -= dx*m3*mag; vy2 -= dy*m3*mag; vz2 -= dz*m3*mag; vx3 += dx*m2*mag; vy3 += dy*m2*mag; vz3 += dz*m2*mag;
    dx = x2 - x4; dy = y2 - y4; dz = z2 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx2 -= dx*m4*mag; vy2 -= dy*m4*mag; vz2 -= dz*m4*mag; vx4 += dx*m2*mag; vy4 += dy*m2*mag; vz4 += dz*m2*mag;
    dx = x3 - x4; dy = y3 - y4; dz = z3 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * Math.sqrt(d2));
    vx3 -= dx*m4*mag; vy3 -= dy*m4*mag; vz3 -= dz*m4*mag; vx4 += dx*m3*mag; vy4 += dy*m3*mag; vz4 += dz*m3*mag;

    x0 += 0.01 * vx0; y0 += 0.01 * vy0; z0 += 0.01 * vz0;
    x1 += 0.01 * vx1; y1 += 0.01 * vy1; z1 += 0.01 * vz1;
    x2 += 0.01 * vx2; y2 += 0.01 * vy2; z2 += 0.01 * vz2;
    x3 += 0.01 * vx3; y3 += 0.01 * vy3; z3 += 0.01 * vz3;
    x4 += 0.01 * vx4; y4 += 0.01 * vy4; z4 += 0.01 * vz4;
  }

  b.x[0] = x0; b.y[0] = y0; b.z[0] = z0; b.vx[0] = vx0; b.vy[0] = vy0; b.vz[0] = vz0;
  b.x[1] = x1; b.y[1] = y1; b.z[1] = z1; b.vx[1] = vx1; b.vy[1] = vy1; b.vz[1] = vz1;
  b.x[2] = x2; b.y[2] = y2; b.z[2] = z2; b.vx[2] = vx2; b.vy[2] = vy2; b.vz[2] = vz2;
  b.x[3] = x3; b.y[3] = y3; b.z[3] = z3; b.vx[3] = vx3; b.vy[3] = vy3; b.vz[3] = vz3;
  b.x[4] = x4; b.y[4] = y4; b.z[4] = z4; b.vx[4] = vx4; b.vy[4] = vy4; b.vz[4] = vz4;
}

const cfg = parseFlags({ warmup: 2, iters: 7, steps: 50000000 });
const wNs = [], iNs = [];
let e0 = 0, e1 = 0;

for (let w = 0; w < cfg.warmup; w++) {
  const b = initBodies();
  const t0 = nowNs();
  advance(b, cfg.steps);
  wNs.push(nowNs() - t0);
  e1 = energy(b);
}
for (let it = 0; it < cfg.iters; it++) {
  const b = initBodies();
  e0 = energy(b);
  const t0 = nowNs();
  advance(b, cfg.steps);
  iNs.push(nowNs() - t0);
  e1 = energy(b);
}
printTimings(`${e0.toFixed(9)} ${e1.toFixed(9)}`, wNs, iNs);
