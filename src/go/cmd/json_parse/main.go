package main

import (
	"fmt"
	"math/bits"
	"os"
	"simd/archsimd"
	"strconv"
	"unsafe"

	"lang-bench/internal/benchutil"
)

type agg struct {
	count      int64
	sumCents   int64
	sumLatency int64
}

type parser struct {
	buf  []byte
	base unsafe.Pointer
	p    int
	end  int
}

func (ps *parser) skipWS() {
	base := ps.base
	p := ps.p
	end := ps.end
	for p < end {
		c := *(*byte)(unsafe.Add(base, p))
		if c != ' ' && c != '\t' && c != '\r' {
			break
		}
		p++
	}
	ps.p = p
}

// AVX2-accelerated JSON string scan: advances past closing '"' respecting '\\' escapes.
func (ps *parser) scanString() (int, int, bool) {
	p := ps.p
	end := ps.end
	base := ps.base
	if p >= end || *(*byte)(unsafe.Add(base, p)) != '"' {
		return 0, 0, false
	}
	p++
	start := p
	vq := archsimd.BroadcastUint8x32('"')
	vb := archsimd.BroadcastUint8x32('\\')

	for p+32 <= end {
		chunk := archsimd.LoadUint8x32Array((*[32]uint8)(unsafe.Add(base, p)))
		m := chunk.Equal(vq).Or(chunk.Equal(vb)).ToBits()
		if m == 0 {
			p += 32
			continue
		}
		p += bits.TrailingZeros32(m)
		if *(*byte)(unsafe.Add(base, p)) == '"' {
			ps.p = p + 1
			return start, p - start, true
		}
		// Escape sequence
		p += 2
	}
	for p < end {
		c := *(*byte)(unsafe.Add(base, p))
		p++
		if c == '"' {
			ps.p = p
			return start, p - 1 - start, true
		}
		if c == '\\' {
			if p >= end {
				return 0, 0, false
			}
			p++
		}
	}
	return 0, 0, false
}

func (ps *parser) parseInt64() (int64, bool) {
	base := ps.base
	p := ps.p
	end := ps.end
	neg := false
	if p < end && *(*byte)(unsafe.Add(base, p)) == '-' {
		neg = true
		p++
	}
	if p >= end {
		return 0, false
	}
	c := *(*byte)(unsafe.Add(base, p))
	if c < '0' || c > '9' {
		return 0, false
	}
	var v int64
	for p < end {
		d := *(*byte)(unsafe.Add(base, p)) - '0'
		if d > 9 {
			break
		}
		v = v*10 + int64(d)
		p++
	}
	ps.p = p
	if neg {
		return -v, true
	}
	return v, true
}

// Parse decimal score directly into exact cents (e.g., 84.75 -> 8475).
func (ps *parser) parseScoreCents() (int64, bool) {
	base := ps.base
	p := ps.p
	end := ps.end
	neg := false
	if p < end && *(*byte)(unsafe.Add(base, p)) == '-' {
		neg = true
		p++
	}
	if p >= end {
		return 0, false
	}
	c := *(*byte)(unsafe.Add(base, p))
	if c < '0' || c > '9' {
		return 0, false
	}
	var whole int64
	for p < end {
		d := *(*byte)(unsafe.Add(base, p)) - '0'
		if d > 9 {
			break
		}
		whole = whole*10 + int64(d)
		p++
	}
	var frac int64
	fdigits := 0
	if p < end && *(*byte)(unsafe.Add(base, p)) == '.' {
		p++
		for p < end {
			d := *(*byte)(unsafe.Add(base, p)) - '0'
			if d > 9 {
				break
			}
			if fdigits < 2 {
				frac = frac*10 + int64(d)
				fdigits++
			}
			p++
		}
	}
	for fdigits < 2 {
		frac *= 10
		fdigits++
	}
	ps.p = p
	res := whole*100 + frac
	if neg {
		return -res, true
	}
	return res, true
}

func (ps *parser) skipArray() bool {
	ps.p++ // '['
	ps.skipWS()
	if ps.p < ps.end && *(*byte)(unsafe.Add(ps.base, ps.p)) == ']' {
		ps.p++
		return true
	}
	for {
		if !ps.skipValue() {
			return false
		}
		ps.skipWS()
		if ps.p >= ps.end {
			return false
		}
		c := *(*byte)(unsafe.Add(ps.base, ps.p))
		if c == ',' {
			ps.p++
			ps.skipWS()
			continue
		}
		if c == ']' {
			ps.p++
			return true
		}
		return false
	}
}

func (ps *parser) skipObject() bool {
	ps.p++ // '{'
	ps.skipWS()
	if ps.p < ps.end && *(*byte)(unsafe.Add(ps.base, ps.p)) == '}' {
		ps.p++
		return true
	}
	for {
		if _, _, ok := ps.scanString(); !ok {
			return false
		}
		ps.skipWS()
		if ps.p >= ps.end || *(*byte)(unsafe.Add(ps.base, ps.p)) != ':' {
			return false
		}
		ps.p++
		ps.skipWS()
		if !ps.skipValue() {
			return false
		}
		ps.skipWS()
		if ps.p >= ps.end {
			return false
		}
		c := *(*byte)(unsafe.Add(ps.base, ps.p))
		if c == ',' {
			ps.p++
			ps.skipWS()
			continue
		}
		if c == '}' {
			ps.p++
			return true
		}
		return false
	}
}

func (ps *parser) skipValue() bool {
	ps.skipWS()
	if ps.p >= ps.end {
		return false
	}
	base := ps.base
	p := ps.p
	end := ps.end
	c := *(*byte)(unsafe.Add(base, p))
	switch {
	case c == '"':
		_, _, ok := ps.scanString()
		return ok
	case c == '{':
		return ps.skipObject()
	case c == '[':
		return ps.skipArray()
	case c == 't':
		if p+4 <= end && string(ps.buf[p:p+4]) == "true" {
			ps.p = p + 4
			return true
		}
		return false
	case c == 'f':
		if p+5 <= end && string(ps.buf[p:p+5]) == "false" {
			ps.p = p + 5
			return true
		}
		return false
	case c == 'n':
		if p+4 <= end && string(ps.buf[p:p+4]) == "null" {
			ps.p = p + 4
			return true
		}
		return false
	case c == '-' || (c >= '0' && c <= '9'):
		if c == '-' {
			p++
		}
		for p < end && (*(*byte)(unsafe.Add(base, p))-'0') <= 9 {
			p++
		}
		if p < end && *(*byte)(unsafe.Add(base, p)) == '.' {
			p++
			for p < end && (*(*byte)(unsafe.Add(base, p))-'0') <= 9 {
				p++
			}
		}
		if p < end {
			e := *(*byte)(unsafe.Add(base, p))
			if e == 'e' || e == 'E' {
				p++
				if p < end {
					s := *(*byte)(unsafe.Add(base, p))
					if s == '+' || s == '-' {
						p++
					}
				}
				for p < end && (*(*byte)(unsafe.Add(base, p))-'0') <= 9 {
					p++
				}
			}
		}
		ps.p = p
		return true
	}
	return false
}

func parseNDJSON(buf []byte, sz int) agg {
	var res agg
	if sz == 0 {
		return res
	}
	ps := parser{
		buf:  buf,
		base: unsafe.Pointer(&buf[0]),
		p:    0,
		end:  sz,
	}
	base := ps.base
	end := ps.end

	for ps.p < end {
		p := ps.p
		for p < end {
			c := *(*byte)(unsafe.Add(base, p))
			if c != '\n' && c != '\r' && c != ' ' && c != '\t' {
				break
			}
			p++
		}
		ps.p = p
		if p >= end {
			break
		}
		if *(*byte)(unsafe.Add(base, p)) != '{' {
			fmt.Fprintln(os.Stderr, "JSON parse error")
			os.Exit(1)
		}
		ps.p = p + 1

		active := false
		regionMatch := false
		var scoreCents int64
		var latencyMS int64
		var retries int64 = 999

		ps.skipWS()
		for ps.p < end && *(*byte)(unsafe.Add(base, ps.p)) != '}' {
			k, kl, ok := ps.scanString()
			if !ok {
				fmt.Fprintln(os.Stderr, "Bad key")
				os.Exit(1)
			}
			ps.skipWS()
			if ps.p >= end || *(*byte)(unsafe.Add(base, ps.p)) != ':' {
				fmt.Fprintln(os.Stderr, "Expected :")
				os.Exit(1)
			}
			ps.p++
			ps.skipWS()

			if kl == 6 && string(buf[k:k+6]) == "active" {
				if ps.p+4 <= end && string(buf[ps.p:ps.p+4]) == "true" {
					active = true
					ps.p += 4
				} else if ps.p+5 <= end && string(buf[ps.p:ps.p+5]) == "false" {
					active = false
					ps.p += 5
				} else {
					os.Exit(1)
				}
			} else if kl == 6 && string(buf[k:k+6]) == "region" {
				v, vl, ok := ps.scanString()
				if !ok {
					os.Exit(1)
				}
				regionMatch = (vl == 10 && string(buf[v:v+10]) == "eu-central")
			} else if kl == 5 && string(buf[k:k+5]) == "score" {
				var ok bool
				scoreCents, ok = ps.parseScoreCents()
				if !ok {
					os.Exit(1)
				}
			} else if kl == 4 && string(buf[k:k+4]) == "meta" {
				if ps.p >= end || *(*byte)(unsafe.Add(base, ps.p)) != '{' {
					os.Exit(1)
				}
				ps.p++
				ps.skipWS()
				for ps.p < end && *(*byte)(unsafe.Add(base, ps.p)) != '}' {
					mk, mkl, ok := ps.scanString()
					if !ok {
						os.Exit(1)
					}
					ps.skipWS()
					if ps.p >= end || *(*byte)(unsafe.Add(base, ps.p)) != ':' {
						os.Exit(1)
					}
					ps.p++
					ps.skipWS()
					if mkl == 10 && string(buf[mk:mk+10]) == "latency_ms" {
						latencyMS, ok = ps.parseInt64()
						if !ok {
							os.Exit(1)
						}
					} else if mkl == 7 && string(buf[mk:mk+7]) == "retries" {
						retries, ok = ps.parseInt64()
						if !ok {
							os.Exit(1)
						}
					} else {
						if !ps.skipValue() {
							os.Exit(1)
						}
					}
					ps.skipWS()
					if ps.p < end && *(*byte)(unsafe.Add(base, ps.p)) == ',' {
						ps.p++
						ps.skipWS()
					}
				}
				if ps.p >= end || *(*byte)(unsafe.Add(base, ps.p)) != '}' {
					os.Exit(1)
				}
				ps.p++
			} else {
				if !ps.skipValue() {
					os.Exit(1)
				}
			}

			ps.skipWS()
			if ps.p < end && *(*byte)(unsafe.Add(base, ps.p)) == ',' {
				ps.p++
				ps.skipWS()
			}
		}
		if ps.p >= end || *(*byte)(unsafe.Add(base, ps.p)) != '}' {
			os.Exit(1)
		}
		ps.p++

		if active && regionMatch && retries <= 2 {
			res.count++
			res.sumCents += scoreCents
			res.sumLatency += latencyMS
		}
	}

	archsimd.ClearAVXUpperBits()
	return res
}

func main() {
	warmup := 2
	iters := 5
	file := "data/events_100mb.ndjson"
	cpuprofile := ""

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--warmup"); ok {
			warmup, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--iters"); ok {
			iters, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--file"); ok {
			file = v
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--cpuprofile"); ok {
			cpuprofile = v
			i = ni
		}
	}

	raw, err := os.ReadFile(file)
	if err != nil {
		fmt.Fprintf(os.Stderr, "read error: %v\n", err)
		os.Exit(1)
	}
	sz := len(raw)
	// Pad with 64 zero bytes so AVX2 32-byte loads never read out of bounds
	buf := make([]byte, sz+64)
	copy(buf, raw)

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)
	var res agg

	for w := 0; w < warmup; w++ {
		t0 := benchutil.NowNS()
		res = parseNDJSON(buf, sz)
		wNS[w] = benchutil.NowNS() - t0
	}
	for it := 0; it < iters; it++ {
		t0 := benchutil.NowNS()
		res = parseNDJSON(buf, sz)
		iNS[it] = benchutil.NowNS() - t0
	}

	stopProf()

	chk := fmt.Sprintf("%d:%d:%d", res.count, res.sumCents, res.sumLatency)
	benchutil.PrintTimings(chk, wNS, iNS)
}
