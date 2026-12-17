package main

import (
	"fmt"
	"math"
	"os"
	"simd/archsimd"
	"strconv"

	"lang-bench/internal/benchutil"
)

const (
	nBodies     = 5
	solarMass   = 4.0 * math.Pi * math.Pi
	daysPerYear = 365.24
)

type bodies struct {
	x, y, z    [8]float64
	vx, vy, vz [8]float64
	mass       [8]float64
}

func initBodies(b *bodies) {
	*b = bodies{}
	// Sun
	b.mass[0] = solarMass
	// Jupiter
	b.x[1] = 4.84143144246472090e+00
	b.y[1] = -1.16032004402742839e+00
	b.z[1] = -1.03622044471123109e-01
	b.vx[1] = 1.66007664274403694e-03 * daysPerYear
	b.vy[1] = 7.69901118419740425e-03 * daysPerYear
	b.vz[1] = -6.90460016972063023e-05 * daysPerYear
	b.mass[1] = 9.54791938424326609e-04 * solarMass
	// Saturn
	b.x[2] = 8.34336671824457987e+00
	b.y[2] = 4.12479856412430479e+00
	b.z[2] = -4.03523417114321381e-01
	b.vx[2] = -2.76742510726862411e-03 * daysPerYear
	b.vy[2] = 4.99852801234917238e-03 * daysPerYear
	b.vz[2] = 2.30417297573763929e-05 * daysPerYear
	b.mass[2] = 2.85885980666130812e-04 * solarMass
	// Uranus
	b.x[3] = 1.28943695621391310e+01
	b.y[3] = -1.51111514016986312e+01
	b.z[3] = -2.23307578892655734e-01
	b.vx[3] = 2.96460137564761618e-03 * daysPerYear
	b.vy[3] = 2.37847173959480950e-03 * daysPerYear
	b.vz[3] = -2.96589568540237556e-05 * daysPerYear
	b.mass[3] = 4.36624404335156298e-05 * solarMass
	// Neptune
	b.x[4] = 1.53796971148509165e+01
	b.y[4] = -2.59193146099879641e+01
	b.z[4] = 1.79258772950371181e-01
	b.vx[4] = 2.68067772490389322e-03 * daysPerYear
	b.vy[4] = 1.62824170038242295e-03 * daysPerYear
	b.vz[4] = -9.51592254519715870e-05 * daysPerYear
	b.mass[4] = 5.15138902046611451e-05 * solarMass

	var px, py, pz float64
	for i := 0; i < nBodies; i++ {
		px += b.vx[i] * b.mass[i]
		py += b.vy[i] * b.mass[i]
		pz += b.vz[i] * b.mass[i]
	}
	b.vx[0] = -px / solarMass
	b.vy[0] = -py / solarMass
	b.vz[0] = -pz / solarMass
}

func energy(b *bodies) float64 {
	var e float64
	for i := 0; i < nBodies; i++ {
		e += 0.5 * b.mass[i] * (b.vx[i]*b.vx[i] + b.vy[i]*b.vy[i] + b.vz[i]*b.vz[i])
		for j := i + 1; j < nBodies; j++ {
			dx := b.x[i] - b.x[j]
			dy := b.y[i] - b.y[j]
			dz := b.z[i] - b.z[j]
			e -= (b.mass[i] * b.mass[j]) / math.Sqrt(dx*dx+dy*dy+dz*dz)
		}
	}
	return e
}

func advanceAVX2(b *bodies, steps int64) {
	var dx0, dy0, dz0, mag0 [4]float64
	var dx1, dy1, dz1, mag1 [4]float64
	var dx2, dy2, dz2, mag2 [4]float64
	// Pad lanes 2, 3 of third chunk with 1.0 to avoid div-by-zero
	dx2[2], dx2[3] = 1.0, 1.0
	dy2[2], dy2[3] = 1.0, 1.0
	dz2[2], dz2[3] = 1.0, 1.0

	vdt := archsimd.BroadcastFloat64x4(0.01)
	vnegHalf := archsimd.BroadcastFloat64x4(-0.5)
	vthreeHalf := archsimd.BroadcastFloat64x4(1.5)

	x0, y0, z0 := b.x[0], b.y[0], b.z[0]
	x1, y1, z1 := b.x[1], b.y[1], b.z[1]
	x2, y2, z2 := b.x[2], b.y[2], b.z[2]
	x3, y3, z3 := b.x[3], b.y[3], b.z[3]
	x4, y4, z4 := b.x[4], b.y[4], b.z[4]

	vx0, vy0, vz0 := b.vx[0], b.vy[0], b.vz[0]
	vx1, vy1, vz1 := b.vx[1], b.vy[1], b.vz[1]
	vx2, vy2, vz2 := b.vx[2], b.vy[2], b.vz[2]
	vx3, vy3, vz3 := b.vx[3], b.vy[3], b.vz[3]
	vx4, vy4, vz4 := b.vx[4], b.vy[4], b.vz[4]

	m0, m1, m2, m3, m4 := b.mass[0], b.mass[1], b.mass[2], b.mass[3], b.mass[4]

	for step := int64(0); step < steps; step++ {
		// 10 unique pairs across 3 AVX2 Float64x4 vectors
		dx0[0], dy0[0], dz0[0] = x0-x1, y0-y1, z0-z1
		dx0[1], dy0[1], dz0[1] = x0-x2, y0-y2, z0-z2
		dx0[2], dy0[2], dz0[2] = x0-x3, y0-y3, z0-z3
		dx0[3], dy0[3], dz0[3] = x0-x4, y0-y4, z0-z4

		dx1[0], dy1[0], dz1[0] = x1-x2, y1-y2, z1-z2
		dx1[1], dy1[1], dz1[1] = x1-x3, y1-y3, z1-z3
		dx1[2], dy1[2], dz1[2] = x1-x4, y1-y4, z1-z4
		dx1[3], dy1[3], dz1[3] = x2-x3, y2-y3, z2-z3

		dx2[0], dy2[0], dz2[0] = x2-x4, y2-y4, z2-z4
		dx2[1], dy2[1], dz2[1] = x3-x4, y3-y4, z3-z4

		// Load all 3 chunks and interleave independent FMA chains to maximize Zen 3 ILP
		vxA := archsimd.LoadFloat64x4Array(&dx0)
		vyA := archsimd.LoadFloat64x4Array(&dy0)
		vzA := archsimd.LoadFloat64x4Array(&dz0)
		d2A := vxA.MulAdd(vxA, vyA.MulAdd(vyA, vzA.Mul(vzA)))

		vxB := archsimd.LoadFloat64x4Array(&dx1)
		vyB := archsimd.LoadFloat64x4Array(&dy1)
		vzB := archsimd.LoadFloat64x4Array(&dz1)
		d2B := vxB.MulAdd(vxB, vyB.MulAdd(vyB, vzB.Mul(vzB)))

		vxC := archsimd.LoadFloat64x4Array(&dx2)
		vyC := archsimd.LoadFloat64x4Array(&dy2)
		vzC := archsimd.LoadFloat64x4Array(&dz2)
		d2C := vxC.MulAdd(vxC, vyC.MulAdd(vyC, vzC.Mul(vzC)))

		// Hardware VRSQRTPS + 2 double-precision Newton-Raphson FMA steps = full 53-bit IEEE-754
		rA := d2A.ConvertToFloat32().ReciprocalSqrt().ConvertToFloat64()
		rB := d2B.ConvertToFloat32().ReciprocalSqrt().ConvertToFloat64()
		rC := d2C.ConvertToFloat32().ReciprocalSqrt().ConvertToFloat64()

		nhA := vnegHalf.Mul(d2A)
		nhB := vnegHalf.Mul(d2B)
		nhC := vnegHalf.Mul(d2C)

		rA = rA.Mul(nhA.MulAdd(rA.Mul(rA), vthreeHalf))
		rB = rB.Mul(nhB.MulAdd(rB.Mul(rB), vthreeHalf))
		rC = rC.Mul(nhC.MulAdd(rC.Mul(rC), vthreeHalf))

		rA = rA.Mul(nhA.MulAdd(rA.Mul(rA), vthreeHalf))
		rB = rB.Mul(nhB.MulAdd(rB.Mul(rB), vthreeHalf))
		rC = rC.Mul(nhC.MulAdd(rC.Mul(rC), vthreeHalf))

		vdt.Mul(rA.Mul(rA).Mul(rA)).StoreArray(&mag0)
		vdt.Mul(rB.Mul(rB).Mul(rB)).StoreArray(&mag1)
		vdt.Mul(rC.Mul(rC).Mul(rC)).StoreArray(&mag2)
		archsimd.ClearAVXUpperBits()

		var s float64
		s = mag0[0]
		vx0 -= dx0[0] * m1 * s
		vy0 -= dy0[0] * m1 * s
		vz0 -= dz0[0] * m1 * s
		vx1 += dx0[0] * m0 * s
		vy1 += dy0[0] * m0 * s
		vz1 += dz0[0] * m0 * s

		s = mag0[1]
		vx0 -= dx0[1] * m2 * s
		vy0 -= dy0[1] * m2 * s
		vz0 -= dz0[1] * m2 * s
		vx2 += dx0[1] * m0 * s
		vy2 += dy0[1] * m0 * s
		vz2 += dz0[1] * m0 * s

		s = mag0[2]
		vx0 -= dx0[2] * m3 * s
		vy0 -= dy0[2] * m3 * s
		vz0 -= dz0[2] * m3 * s
		vx3 += dx0[2] * m0 * s
		vy3 += dy0[2] * m0 * s
		vz3 += dz0[2] * m0 * s

		s = mag0[3]
		vx0 -= dx0[3] * m4 * s
		vy0 -= dy0[3] * m4 * s
		vz0 -= dz0[3] * m4 * s
		vx4 += dx0[3] * m0 * s
		vy4 += dy0[3] * m0 * s
		vz4 += dz0[3] * m0 * s

		s = mag1[0]
		vx1 -= dx1[0] * m2 * s
		vy1 -= dy1[0] * m2 * s
		vz1 -= dz1[0] * m2 * s
		vx2 += dx1[0] * m1 * s
		vy2 += dy1[0] * m1 * s
		vz2 += dz1[0] * m1 * s

		s = mag1[1]
		vx1 -= dx1[1] * m3 * s
		vy1 -= dy1[1] * m3 * s
		vz1 -= dz1[1] * m3 * s
		vx3 += dx1[1] * m1 * s
		vy3 += dy1[1] * m1 * s
		vz3 += dz1[1] * m1 * s

		s = mag1[2]
		vx1 -= dx1[2] * m4 * s
		vy1 -= dy1[2] * m4 * s
		vz1 -= dz1[2] * m4 * s
		vx4 += dx1[2] * m1 * s
		vy4 += dy1[2] * m1 * s
		vz4 += dz1[2] * m1 * s

		s = mag1[3]
		vx2 -= dx1[3] * m3 * s
		vy2 -= dy1[3] * m3 * s
		vz2 -= dz1[3] * m3 * s
		vx3 += dx1[3] * m2 * s
		vy3 += dy1[3] * m2 * s
		vz3 += dz1[3] * m2 * s

		s = mag2[0]
		vx2 -= dx2[0] * m4 * s
		vy2 -= dy2[0] * m4 * s
		vz2 -= dz2[0] * m4 * s
		vx4 += dx2[0] * m2 * s
		vy4 += dy2[0] * m2 * s
		vz4 += dz2[0] * m2 * s

		s = mag2[1]
		vx3 -= dx2[1] * m4 * s
		vy3 -= dy2[1] * m4 * s
		vz3 -= dz2[1] * m4 * s
		vx4 += dx2[1] * m3 * s
		vy4 += dy2[1] * m3 * s
		vz4 += dz2[1] * m3 * s

		x0 += 0.01 * vx0
		y0 += 0.01 * vy0
		z0 += 0.01 * vz0
		x1 += 0.01 * vx1
		y1 += 0.01 * vy1
		z1 += 0.01 * vz1
		x2 += 0.01 * vx2
		y2 += 0.01 * vy2
		z2 += 0.01 * vz2
		x3 += 0.01 * vx3
		y3 += 0.01 * vy3
		z3 += 0.01 * vz3
		x4 += 0.01 * vx4
		y4 += 0.01 * vy4
		z4 += 0.01 * vz4
	}

	b.x[0], b.y[0], b.z[0], b.vx[0], b.vy[0], b.vz[0] = x0, y0, z0, vx0, vy0, vz0
	b.x[1], b.y[1], b.z[1], b.vx[1], b.vy[1], b.vz[1] = x1, y1, z1, vx1, vy1, vz1
	b.x[2], b.y[2], b.z[2], b.vx[2], b.vy[2], b.vz[2] = x2, y2, z2, vx2, vy2, vz2
	b.x[3], b.y[3], b.z[3], b.vx[3], b.vy[3], b.vz[3] = x3, y3, z3, vx3, vy3, vz3
	b.x[4], b.y[4], b.z[4], b.vx[4], b.vy[4], b.vz[4] = x4, y4, z4, vx4, vy4, vz4
}

func main() {
	warmup := 2
	iters := 7
	var steps int64 = 50000000
	cpuprofile := ""

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--warmup"); ok {
			warmup, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--iters"); ok {
			iters, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--steps"); ok {
			steps, _ = strconv.ParseInt(v, 10, 64)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--cpuprofile"); ok {
			cpuprofile = v
			i = ni
		}
	}

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)
	var e0, e1 float64

	for w := 0; w < warmup; w++ {
		var b bodies
		initBodies(&b)
		t0 := benchutil.NowNS()
		advanceAVX2(&b, steps)
		wNS[w] = benchutil.NowNS() - t0
		e1 = energy(&b)
	}
	for it := 0; it < iters; it++ {
		var b bodies
		initBodies(&b)
		e0 = energy(&b)
		t0 := benchutil.NowNS()
		advanceAVX2(&b, steps)
		iNS[it] = benchutil.NowNS() - t0
		e1 = energy(&b)
	}

	stopProf()

	chk := fmt.Sprintf("%.9f %.9f", e0, e1)
	benchutil.PrintTimings(chk, wNS, iNS)
}
