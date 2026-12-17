package main

import (
	"fmt"
	"math"
	"math/bits"
	"os"
	"strconv"
	"unsafe"

	"lang-bench/internal/benchutil"
)

const (
	segBytes  = 32768
	segBits   = segBytes * 8
	patPeriod = 3 * 5 * 7 * 11 * 13 // 15015 bytes exact odd-bit period
)

type sieveRes struct {
	count   uint64
	largest uint64
}

func runSieve(limit uint64) sieveRes {
	if limit < 2 {
		return sieveRes{0, 0}
	}
	if limit == 2 {
		return sieveRes{1, 2}
	}

	sq := uint64(math.Sqrt(float64(limit))) + 1
	smallComp := make([]byte, sq+2)
	primes := make([]uint32, 0, sq/2+16)
	nextIdx := make([]uint64, 0, sq/2+16)

	for i := uint64(3); i <= sq; i += 2 {
		if smallComp[i] == 0 {
			if i > 13 {
				primes = append(primes, uint32(i))
				nextIdx = append(nextIdx, (i*i-3)>>1)
			}
			for j := i * i; j <= sq; j += i * 2 {
				smallComp[j] = 1
			}
		}
	}

	// Build cyclic pre-sieved pattern for primes 3, 5, 7, 11, 13
	pat := make([]byte, patPeriod+segBytes+64)
	pre := [5]uint64{3, 5, 7, 11, 13}
	const patBits = uint64(patPeriod) * 8
	for _, p := range pre {
		start := (p - 3) >> 1
		for idx := start; idx < patBits; idx += p {
			pat[idx>>3] |= byte(1) << (idx & 7)
		}
	}
	for off := patPeriod; off < patPeriod+segBytes; off += patPeriod {
		chunk := patPeriod
		if patPeriod+segBytes-off < chunk {
			chunk = patPeriod + segBytes - off
		}
		copy(pat[off:off+chunk], pat[:chunk])
	}

	var seg [segBytes]byte
	segPtr := unsafe.Pointer(&seg[0])
	segWords := (*[segBytes / 8]uint64)(segPtr)

	maxBit := (limit - 3) >> 1
	totalBits := maxBit + 1

	var count uint64 = 1 // prime 2
	var largest uint64 = 2
	for _, p := range pre {
		if p <= limit {
			count++
			largest = p
		}
	}

	nprimes := len(primes)
	var primesPtr, nextPtr unsafe.Pointer
	if nprimes > 0 {
		primesPtr = unsafe.Pointer(&primes[0])
		nextPtr = unsafe.Pointer(&nextIdx[0])
	}

	for low := uint64(0); low < totalBits; low += segBits {
		high := low + segBits
		if high > totalBits {
			high = totalBits
		}
		curBits := high - low
		curBytes := int((curBits + 7) >> 3)

		patOff := int((low >> 3) % patPeriod)
		copy(seg[:curBytes], pat[patOff:patOff+curBytes])

		lim := uintptr(curBits)
		for k := 0; k < nprimes; k++ {
			np := (*uint64)(unsafe.Add(nextPtr, uintptr(k)*8))
			j := *np
			if j >= high {
				continue
			}
			p := uintptr(*(*uint32)(unsafe.Add(primesPtr, uintptr(k)*4)))
			loc := uintptr(j - low)
			p3 := p * 3
			for loc+p3 < lim {
				*(*byte)(unsafe.Add(segPtr, loc>>3)) |= byte(1) << (loc & 7)
				loc += p
				*(*byte)(unsafe.Add(segPtr, loc>>3)) |= byte(1) << (loc & 7)
				loc += p
				*(*byte)(unsafe.Add(segPtr, loc>>3)) |= byte(1) << (loc & 7)
				loc += p
				*(*byte)(unsafe.Add(segPtr, loc>>3)) |= byte(1) << (loc & 7)
				loc += p
			}
			for loc < lim {
				*(*byte)(unsafe.Add(segPtr, loc>>3)) |= byte(1) << (loc & 7)
				loc += p
			}
			*np = low + uint64(loc)
		}

		// Mask out trailing bits beyond curBits in final byte
		if rem := uint(curBits & 7); rem != 0 {
			seg[curBytes-1] |= ^byte((1 << rem) - 1)
		}

		// Hardware POPCNT via 64-bit word view
		fullWords := curBytes >> 3
		var segPrimes uint64
		w := 0
		for ; w+3 < fullWords; w += 4 {
			segPrimes += uint64(bits.OnesCount64(^segWords[w])) +
				uint64(bits.OnesCount64(^segWords[w+1])) +
				uint64(bits.OnesCount64(^segWords[w+2])) +
				uint64(bits.OnesCount64(^segWords[w+3]))
		}
		for ; w < fullWords; w++ {
			segPrimes += uint64(bits.OnesCount64(^segWords[w]))
		}
		for b := fullWords << 3; b < curBytes; b++ {
			segPrimes += uint64(bits.OnesCount8(^seg[b]))
		}
		count += segPrimes

		if segPrimes > 0 {
			for b := curBytes - 1; b >= 0; b-- {
				inv := ^seg[b]
				if inv != 0 {
					bit := uint64(bits.Len8(inv) - 1)
					idx := low + (uint64(b) << 3) + bit
					cand := 2*idx + 3
					if cand <= limit && cand > largest {
						largest = cand
					}
					break
				}
			}
		}
	}

	return sieveRes{count: count, largest: largest}
}

func main() {
	warmup := 2
	iters := 7
	var limit uint64 = 1000000000
	cpuprofile := ""

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--warmup"); ok {
			warmup, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--iters"); ok {
			iters, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--limit"); ok {
			limit, _ = strconv.ParseUint(v, 10, 64)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--cpuprofile"); ok {
			cpuprofile = v
			i = ni
		}
	}

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)
	var res sieveRes

	for w := 0; w < warmup; w++ {
		t0 := benchutil.NowNS()
		res = runSieve(limit)
		wNS[w] = benchutil.NowNS() - t0
	}
	for it := 0; it < iters; it++ {
		t0 := benchutil.NowNS()
		res = runSieve(limit)
		iNS[it] = benchutil.NowNS() - t0
	}

	stopProf()

	chk := fmt.Sprintf("%d:%d", res.count, res.largest)
	benchutil.PrintTimings(chk, wNS, iNS)
}
