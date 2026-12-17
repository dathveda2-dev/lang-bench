package main

import (
	"fmt"
	"math"
	"os"
	"runtime"
	"simd/archsimd"
	"strconv"
	"sync"
	"sync/atomic"
	"unsafe"

	"lang-bench/internal/benchutil"
)

const (
	mcSize = 64
	kcSize = 256
	ncMax  = 128 // 128*256*8 = 256 KiB per worker Bpack -> 100% resident in Zen 3 512 KiB L2
	mrSize = 4
	nrSize = 8
)

// microkernel4x8 computes C[0:4, 0:8] = (zeroC ? 0 : C[0:4, 0:8]) + A[0:4, 0:kc] * Bpack[0:kc, 0:8]
// using 8 YMM accumulators + 2 B YMM registers + 1 A broadcast register (11/15 YMM regs -> zero spills).
func microkernel4x8(kc int, aPtr unsafe.Pointer, ldaBytes uintptr, bpPtr unsafe.Pointer, cPtr unsafe.Pointer, ldcBytes uintptr, zeroC bool) {
	c1p := unsafe.Add(cPtr, ldcBytes)
	c2p := unsafe.Add(c1p, ldcBytes)
	c3p := unsafe.Add(c2p, ldcBytes)

	var c00, c01, c10, c11, c20, c21, c30, c31 archsimd.Float64x4
	if !zeroC {
		c00 = archsimd.LoadFloat64x4Array((*[4]float64)(cPtr))
		c01 = archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(cPtr, 32)))
		c10 = archsimd.LoadFloat64x4Array((*[4]float64)(c1p))
		c11 = archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(c1p, 32)))
		c20 = archsimd.LoadFloat64x4Array((*[4]float64)(c2p))
		c21 = archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(c2p, 32)))
		c30 = archsimd.LoadFloat64x4Array((*[4]float64)(c3p))
		c31 = archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(c3p, 32)))
	}

	a0 := aPtr
	a1 := unsafe.Add(a0, ldaBytes)
	a2 := unsafe.Add(a1, ldaBytes)
	a3 := unsafe.Add(a2, ldaBytes)

	for p := 0; p < kc; p++ {
		b0 := archsimd.LoadFloat64x4Array((*[4]float64)(bpPtr))
		b1 := archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(bpPtr, 32)))
		bpPtr = unsafe.Add(bpPtr, 64)

		va0 := archsimd.BroadcastFloat64x4(*(*float64)(a0))
		c00 = va0.MulAdd(b0, c00)
		c01 = va0.MulAdd(b1, c01)
		a0 = unsafe.Add(a0, 8)

		va1 := archsimd.BroadcastFloat64x4(*(*float64)(a1))
		c10 = va1.MulAdd(b0, c10)
		c11 = va1.MulAdd(b1, c11)
		a1 = unsafe.Add(a1, 8)

		va2 := archsimd.BroadcastFloat64x4(*(*float64)(a2))
		c20 = va2.MulAdd(b0, c20)
		c21 = va2.MulAdd(b1, c21)
		a2 = unsafe.Add(a2, 8)

		va3 := archsimd.BroadcastFloat64x4(*(*float64)(a3))
		c30 = va3.MulAdd(b0, c30)
		c31 = va3.MulAdd(b1, c31)
		a3 = unsafe.Add(a3, 8)
	}

	c00.StoreArray((*[4]float64)(cPtr))
	c01.StoreArray((*[4]float64)(unsafe.Add(cPtr, 32)))
	c10.StoreArray((*[4]float64)(c1p))
	c11.StoreArray((*[4]float64)(unsafe.Add(c1p, 32)))
	c20.StoreArray((*[4]float64)(c2p))
	c21.StoreArray((*[4]float64)(unsafe.Add(c2p, 32)))
	c30.StoreArray((*[4]float64)(c3p))
	c31.StoreArray((*[4]float64)(unsafe.Add(c3p, 32)))
	archsimd.ClearAVXUpperBits()
}

func matmulAVX2(n int, A, B, C []float64, threads int) {
	if n == 0 {
		return
	}
	if threads < 1 {
		threads = 1
	}

	// Pick column panel width ncStep (multiple of 8, <= ncMax) so all threads get disjoint column panels
	// of C (zero barriers, zero false sharing, zero redundant B packing, L2-resident Bpack).
	ncStep := (n + threads - 1) / threads
	ncStep = ((ncStep + nrSize - 1) / nrSize) * nrSize
	if ncStep < nrSize {
		ncStep = nrSize
	}
	if ncStep > ncMax {
		ncStep = ncMax
	}

	aBase := unsafe.Pointer(&A[0])
	cBase := unsafe.Pointer(&C[0])
	strideBytes := uintptr(n) * 8

	var nextJC atomic.Int64
	var wg sync.WaitGroup
	wg.Add(threads)

	for t := 0; t < threads; t++ {
		go func() {
			defer wg.Done()
			bpack := make([]float64, kcSize*ncStep)
			bpBase := unsafe.Pointer(&bpack[0])

			for {
				jc := int(nextJC.Add(int64(ncStep)) - int64(ncStep))
				if jc >= n {
					return
				}
				nc := ncStep
				if jc+nc > n {
					nc = n - jc
				}
				nstrips := (nc + nrSize - 1) / nrSize

				for pc := 0; pc < n; pc += kcSize {
					kc := kcSize
					if pc+kc > n {
						kc = n - pc
					}
					zeroC := pc == 0

					// Pack B[pc:pc+kc, jc:jc+nc] into contiguous 8-column strips
					for s := 0; s < nstrips; s++ {
						j0 := jc + s*nrSize
						w := nrSize
						if j0+w > jc+nc {
							w = jc + nc - j0
						}
						dstOff := s * kc * nrSize
						if w == nrSize {
							for p := 0; p < kc; p++ {
								srcOff := (pc+p)*n + j0
								dOff := dstOff + p*nrSize
								copy(bpack[dOff:dOff+nrSize], B[srcOff:srcOff+nrSize])
							}
						} else {
							for p := 0; p < kc; p++ {
								srcOff := (pc+p)*n + j0
								dOff := dstOff + p*nrSize
								for jj := 0; jj < w; jj++ {
									bpack[dOff+jj] = B[srcOff+jj]
								}
								for jj := w; jj < nrSize; jj++ {
									bpack[dOff+jj] = 0.0
								}
							}
						}
					}

					for ic := 0; ic < n; ic += mcSize {
						mc := mcSize
						if ic+mc > n {
							mc = n - ic
						}
						for s := 0; s < nstrips; s++ {
							j0 := jc + s*nrSize
							w := nrSize
							if j0+w > jc+nc {
								w = jc + nc - j0
							}
							bpStrip := unsafe.Add(bpBase, uintptr(s*kc*nrSize)*8)
							i := 0
							if w == nrSize {
								for ; i+mrSize <= mc; i += mrSize {
									aPtr := unsafe.Add(aBase, uintptr((ic+i)*n+pc)*8)
									cPtr := unsafe.Add(cBase, uintptr((ic+i)*n+j0)*8)
									microkernel4x8(kc, aPtr, strideBytes, bpStrip, cPtr, strideBytes, zeroC)
								}
							}
							for ; i < mc; i++ {
								crow := C[(ic+i)*n+j0 : (ic+i)*n+j0+w]
								if zeroC {
									for jj := 0; jj < w; jj++ {
										crow[jj] = 0.0
									}
								}
								arow := A[(ic+i)*n+pc : (ic+i)*n+pc+kc]
								bpSlice := bpack[s*kc*nrSize : (s+1)*kc*nrSize]
								for p := 0; p < kc; p++ {
									a := arow[p]
									bOff := p * nrSize
									for jj := 0; jj < w; jj++ {
										crow[jj] += a * bpSlice[bOff+jj]
									}
								}
							}
						}
					}
				}
			}
		}()
	}
	wg.Wait()
}

func main() {
	warmup := 1
	iters := 5
	n := 2048
	seed := 42
	threads := 16
	cpuprofile := ""

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--warmup"); ok {
			warmup, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--iters"); ok {
			iters, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--size"); ok {
			n, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--seed"); ok {
			seed, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--threads"); ok {
			threads, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--cpuprofile"); ok {
			cpuprofile = v
			i = ni
		}
	}

	if threads > 0 {
		runtime.GOMAXPROCS(threads)
	}

	elems := n * n
	A := make([]float64, elems)
	B := make([]float64, elems)
	C := make([]float64, elems)

	const inv512 = 1.0 / 512.0
	for i := 0; i < n; i++ {
		rowOff := i * n
		for j := 0; j < n; j++ {
			A[rowOff+j] = float64(((i*131+j*17+seed)&1023)-512) * inv512
			B[rowOff+j] = float64(((i*37+j*197+seed)&1023)-512) * inv512
		}
	}

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)

	for w := 0; w < warmup; w++ {
		t0 := benchutil.NowNS()
		matmulAVX2(n, A, B, C, threads)
		wNS[w] = benchutil.NowNS() - t0
	}
	for it := 0; it < iters; it++ {
		t0 := benchutil.NowNS()
		matmulAVX2(n, A, B, C, threads)
		iNS[it] = benchutil.NowNS() - t0
	}

	stopProf()

	var trace, sq float64
	for i := 0; i < n; i++ {
		trace += C[i*n+i]
	}
	for _, v := range C {
		sq += v * v
	}

	chk := fmt.Sprintf("%.6f %.6f", trace, math.Sqrt(sq))
	benchutil.PrintTimings(chk, wNS, iNS)
}
