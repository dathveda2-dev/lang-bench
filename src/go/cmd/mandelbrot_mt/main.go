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

var rev4 = [16]byte{0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15}

func runMandelbrot(size, threads int, out []byte) uint32 {
	if threads < 1 {
		threads = 1
	}
	rowBytes := size >> 3
	invN := 2.0 / float64(size)
	crTbl := make([]float64, size)
	ciTbl := make([]float64, size)
	for x := 0; x < size; x++ {
		fx := float64(x)
		crTbl[x] = math.FMA(fx, invN, -1.5)
		ciTbl[x] = math.FMA(fx, invN, -1.0)
	}

	crBase := unsafe.Pointer(&crTbl[0])
	ciBase := unsafe.Pointer(&ciTbl[0])
	outBase := unsafe.Pointer(&out[0])

	var nextRow atomic.Int64
	var wg sync.WaitGroup
	wg.Add(threads)

	for t := 0; t < threads; t++ {
		go func() {
			defer func() {
				archsimd.ClearAVXUpperBits()
				wg.Done()
			}()
			vfour := archsimd.BroadcastFloat64x4(4.0)
			const chunk = 16

			for {
				yStart := int(nextRow.Add(chunk) - chunk)
				if yStart >= size {
					return
				}
				yEnd := yStart + chunk
				if yEnd > size {
					yEnd = size
				}

				for y := yStart; y < yEnd; y++ {
					ci := archsimd.BroadcastFloat64x4(*(*float64)(unsafe.Add(ciBase, uintptr(y)*8)))
					rowPtr := unsafe.Add(outBase, uintptr(y)*uintptr(rowBytes))

					for xb := 0; xb < rowBytes; xb++ {
						x := xb << 3
						cr0 := archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(crBase, uintptr(x)*8)))
						cr1 := archsimd.LoadFloat64x4Array((*[4]float64)(unsafe.Add(crBase, uintptr(x+4)*8)))
						zr0, zi0 := cr0, ci
						zr1, zi1 := cr1, ci
						tr0, ti0 := zr0.Mul(zr0), zi0.Mul(zi0)
						tr1, ti1 := zr1.Mul(zr1), zi1.Mul(zi1)

						// 49 remaining iterations (first iter from z=0 gives z1 = c)
						for iter := 0; iter < 49; iter++ {
							if (iter & 3) == 3 {
								m0 := tr0.Add(ti0).LessEqual(vfour).ToBits()
								m1 := tr1.Add(ti1).LessEqual(vfour).ToBits()
								if (m0 | m1) == 0 {
									break
								}
							}
							zi0 = zr0.Add(zr0).MulAdd(zi0, ci)
							zr0 = tr0.Sub(ti0).Add(cr0)
							tr0 = zr0.Mul(zr0)
							ti0 = zi0.Mul(zi0)

							zi1 = zr1.Add(zr1).MulAdd(zi1, ci)
							zr1 = tr1.Sub(ti1).Add(cr1)
							tr1 = zr1.Mul(zr1)
							ti1 = zi1.Mul(zi1)
						}

						m0 := tr0.Add(ti0).LessEqual(vfour).ToBits()
						m1 := tr1.Add(ti1).LessEqual(vfour).ToBits()
						*(*byte)(unsafe.Add(rowPtr, uintptr(xb))) = (rev4[m0&0xF] << 4) | rev4[m1&0xF]
					}
				}
			}
		}()
	}
	wg.Wait()

	total := uintptr(size) * uintptr(rowBytes)
	var h uint32 = 0x811c9dc5
	var i uintptr
	for ; i+3 < total; i += 4 {
		h ^= uint32(*(*byte)(unsafe.Add(outBase, i)))
		h *= 0x01000193
		h ^= uint32(*(*byte)(unsafe.Add(outBase, i+1)))
		h *= 0x01000193
		h ^= uint32(*(*byte)(unsafe.Add(outBase, i+2)))
		h *= 0x01000193
		h ^= uint32(*(*byte)(unsafe.Add(outBase, i+3)))
		h *= 0x01000193
	}
	for ; i < total; i++ {
		h ^= uint32(*(*byte)(unsafe.Add(outBase, i)))
		h *= 0x01000193
	}
	return h
}

func main() {
	warmup := 1
	iters := 5
	size := 16000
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
			size, _ = strconv.Atoi(v)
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

	buf := make([]byte, size*(size>>3))

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)
	var h uint32

	for w := 0; w < warmup; w++ {
		t0 := benchutil.NowNS()
		h = runMandelbrot(size, threads, buf)
		wNS[w] = benchutil.NowNS() - t0
	}
	for it := 0; it < iters; it++ {
		t0 := benchutil.NowNS()
		h = runMandelbrot(size, threads, buf)
		iNS[it] = benchutil.NowNS() - t0
	}

	stopProf()

	benchutil.PrintTimings(fmt.Sprintf("%08x", h), wNS, iNS)
}
