package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local common = require("common")
local sqrt = math.sqrt

local PI = 3.141592653589793
local SOLAR_MASS = 4.0 * PI * PI
local DAYS_PER_YEAR = 365.24

local function init_bodies()
  local b = {
    x = ffi.new("double[5]"), y = ffi.new("double[5]"), z = ffi.new("double[5]"),
    vx = ffi.new("double[5]"), vy = ffi.new("double[5]"), vz = ffi.new("double[5]"),
    mass = ffi.new("double[5]"),
  }
  b.mass[0] = SOLAR_MASS
  b.x[1] = 4.84143144246472090e+00;  b.y[1] = -1.16032004402742839e+00; b.z[1] = -1.03622044471123109e-01
  b.vx[1] = 1.66007664274403694e-03 * DAYS_PER_YEAR
  b.vy[1] = 7.69901118419740425e-03 * DAYS_PER_YEAR
  b.vz[1] = -6.90460016972063023e-05 * DAYS_PER_YEAR
  b.mass[1] = 9.54791938424326609e-04 * SOLAR_MASS

  b.x[2] = 8.34336671824457987e+00;  b.y[2] = 4.12479856412430479e+00;  b.z[2] = -4.03523417114321381e-01
  b.vx[2] = -2.76742510726862411e-03 * DAYS_PER_YEAR
  b.vy[2] = 4.99852801234917238e-03 * DAYS_PER_YEAR
  b.vz[2] = 2.30417297573763929e-05 * DAYS_PER_YEAR
  b.mass[2] = 2.85885980666130812e-04 * SOLAR_MASS

  b.x[3] = 1.28943695621391310e+01;  b.y[3] = -1.51111514016986312e+01; b.z[3] = -2.23307578892655734e-01
  b.vx[3] = 2.96460137564761618e-03 * DAYS_PER_YEAR
  b.vy[3] = 2.37847173959480950e-03 * DAYS_PER_YEAR
  b.vz[3] = -2.96589568540237556e-05 * DAYS_PER_YEAR
  b.mass[3] = 4.36624404335156298e-05 * SOLAR_MASS

  b.x[4] = 1.53796971148509165e+01;  b.y[4] = -2.59193146099879641e+01; b.z[4] = 1.79258772950371181e-01
  b.vx[4] = 2.68067772490389322e-03 * DAYS_PER_YEAR
  b.vy[4] = 1.62824170038242295e-03 * DAYS_PER_YEAR
  b.vz[4] = -9.51592254519715870e-05 * DAYS_PER_YEAR
  b.mass[4] = 5.15138902046611451e-05 * SOLAR_MASS

  local px, py, pz = 0, 0, 0
  for i = 0, 4 do
    px = px + b.vx[i] * b.mass[i]
    py = py + b.vy[i] * b.mass[i]
    pz = pz + b.vz[i] * b.mass[i]
  end
  b.vx[0] = -px / SOLAR_MASS; b.vy[0] = -py / SOLAR_MASS; b.vz[0] = -pz / SOLAR_MASS
  return b
end

local function energy(b)
  local e = 0.0
  for i = 0, 4 do
    e = e + 0.5 * b.mass[i] * (b.vx[i]*b.vx[i] + b.vy[i]*b.vy[i] + b.vz[i]*b.vz[i])
    for j = i + 1, 4 do
      local dx, dy, dz = b.x[i] - b.x[j], b.y[i] - b.y[j], b.z[i] - b.z[j]
      e = e - (b.mass[i] * b.mass[j]) / sqrt(dx*dx + dy*dy + dz*dz)
    end
  end
  return e
end

local function advance(b, steps)
  local x0, y0, z0 = b.x[0], b.y[0], b.z[0]
  local x1, y1, z1 = b.x[1], b.y[1], b.z[1]
  local x2, y2, z2 = b.x[2], b.y[2], b.z[2]
  local x3, y3, z3 = b.x[3], b.y[3], b.z[3]
  local x4, y4, z4 = b.x[4], b.y[4], b.z[4]
  local vx0, vy0, vz0 = b.vx[0], b.vy[0], b.vz[0]
  local vx1, vy1, vz1 = b.vx[1], b.vy[1], b.vz[1]
  local vx2, vy2, vz2 = b.vx[2], b.vy[2], b.vz[2]
  local vx3, vy3, vz3 = b.vx[3], b.vy[3], b.vz[3]
  local vx4, vy4, vz4 = b.vx[4], b.vy[4], b.vz[4]
  local m0, m1, m2, m3, m4 = b.mass[0], b.mass[1], b.mass[2], b.mass[3], b.mass[4]

  for _ = 1, steps do
    local dx, dy, dz, d2, mag
    dx, dy, dz = x0 - x1, y0 - y1, z0 - z1; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx0, vy0, vz0 = vx0 - dx*m1*mag, vy0 - dy*m1*mag, vz0 - dz*m1*mag
    vx1, vy1, vz1 = vx1 + dx*m0*mag, vy1 + dy*m0*mag, vz1 + dz*m0*mag

    dx, dy, dz = x0 - x2, y0 - y2, z0 - z2; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx0, vy0, vz0 = vx0 - dx*m2*mag, vy0 - dy*m2*mag, vz0 - dz*m2*mag
    vx2, vy2, vz2 = vx2 + dx*m0*mag, vy2 + dy*m0*mag, vz2 + dz*m0*mag

    dx, dy, dz = x0 - x3, y0 - y3, z0 - z3; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx0, vy0, vz0 = vx0 - dx*m3*mag, vy0 - dy*m3*mag, vz0 - dz*m3*mag
    vx3, vy3, vz3 = vx3 + dx*m0*mag, vy3 + dy*m0*mag, vz3 + dz*m0*mag

    dx, dy, dz = x0 - x4, y0 - y4, z0 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx0, vy0, vz0 = vx0 - dx*m4*mag, vy0 - dy*m4*mag, vz0 - dz*m4*mag
    vx4, vy4, vz4 = vx4 + dx*m0*mag, vy4 + dy*m0*mag, vz4 + dz*m0*mag

    dx, dy, dz = x1 - x2, y1 - y2, z1 - z2; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx1, vy1, vz1 = vx1 - dx*m2*mag, vy1 - dy*m2*mag, vz1 - dz*m2*mag
    vx2, vy2, vz2 = vx2 + dx*m1*mag, vy2 + dy*m1*mag, vz2 + dz*m1*mag

    dx, dy, dz = x1 - x3, y1 - y3, z1 - z3; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx1, vy1, vz1 = vx1 - dx*m3*mag, vy1 - dy*m3*mag, vz1 - dz*m3*mag
    vx3, vy3, vz3 = vx3 + dx*m1*mag, vy3 + dy*m1*mag, vz3 + dz*m1*mag

    dx, dy, dz = x1 - x4, y1 - y4, z1 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx1, vy1, vz1 = vx1 - dx*m4*mag, vy1 - dy*m4*mag, vz1 - dz*m4*mag
    vx4, vy4, vz4 = vx4 + dx*m1*mag, vy4 + dy*m1*mag, vz4 + dz*m1*mag

    dx, dy, dz = x2 - x3, y2 - y3, z2 - z3; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx2, vy2, vz2 = vx2 - dx*m3*mag, vy2 - dy*m3*mag, vz2 - dz*m3*mag
    vx3, vy3, vz3 = vx3 + dx*m2*mag, vy3 + dy*m2*mag, vz3 + dz*m2*mag

    dx, dy, dz = x2 - x4, y2 - y4, z2 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx2, vy2, vz2 = vx2 - dx*m4*mag, vy2 - dy*m4*mag, vz2 - dz*m4*mag
    vx4, vy4, vz4 = vx4 + dx*m2*mag, vy4 + dy*m2*mag, vz4 + dz*m2*mag

    dx, dy, dz = x3 - x4, y3 - y4, z3 - z4; d2 = dx*dx + dy*dy + dz*dz; mag = 0.01 / (d2 * sqrt(d2))
    vx3, vy3, vz3 = vx3 - dx*m4*mag, vy3 - dy*m4*mag, vz3 - dz*m4*mag
    vx4, vy4, vz4 = vx4 + dx*m3*mag, vy4 + dy*m3*mag, vz4 + dz*m3*mag

    x0, y0, z0 = x0 + 0.01 * vx0, y0 + 0.01 * vy0, z0 + 0.01 * vz0
    x1, y1, z1 = x1 + 0.01 * vx1, y1 + 0.01 * vy1, z1 + 0.01 * vz1
    x2, y2, z2 = x2 + 0.01 * vx2, y2 + 0.01 * vy2, z2 + 0.01 * vz2
    x3, y3, z3 = x3 + 0.01 * vx3, y3 + 0.01 * vy3, z3 + 0.01 * vz3
    x4, y4, z4 = x4 + 0.01 * vx4, y4 + 0.01 * vy4, z4 + 0.01 * vz4
  end

  b.x[0], b.y[0], b.z[0], b.vx[0], b.vy[0], b.vz[0] = x0, y0, z0, vx0, vy0, vz0
  b.x[1], b.y[1], b.z[1], b.vx[1], b.vy[1], b.vz[1] = x1, y1, z1, vx1, vy1, vz1
  b.x[2], b.y[2], b.z[2], b.vx[2], b.vy[2], b.vz[2] = x2, y2, z2, vx2, vy2, vz2
  b.x[3], b.y[3], b.z[3], b.vx[3], b.vy[3], b.vz[3] = x3, y3, z3, vx3, vy3, vz3
  b.x[4], b.y[4], b.z[4], b.vx[4], b.vy[4], b.vz[4] = x4, y4, z4, vx4, vy4, vz4
end

local cfg = common.parse_flags({ warmup = 2, iters = 7, steps = 50000000 })
local w_ns, i_ns = {}, {}
local e0, e1 = 0, 0

for w = 1, cfg.warmup do
  local b = init_bodies()
  local t0 = common.now_ns()
  advance(b, cfg.steps)
  w_ns[w] = common.now_ns() - t0
  e1 = energy(b)
end
for it = 1, cfg.iters do
  local b = init_bodies()
  e0 = energy(b)
  local t0 = common.now_ns()
  advance(b, cfg.steps)
  i_ns[it] = common.now_ns() - t0
  e1 = energy(b)
end
common.print_timings(string.format("%.9f %.9f", e0, e1), w_ns, i_ns)
