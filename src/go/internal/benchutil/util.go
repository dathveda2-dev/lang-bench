package benchutil

import (
	"bytes"
	"fmt"
	"os"
	"runtime/pprof"
	"strconv"
	"strings"
	"time"
)

var monoAnchor = time.Now()

// NowNS returns monotonic nanoseconds since package init.
func NowNS() int64 {
	return time.Since(monoAnchor).Nanoseconds()
}

// SplitMix32 matches the exact C/Rust/Zig reference PRNG.
func SplitMix32(state *uint32) uint32 {
	s := *state + 0x9e3779b9
	*state = s
	z := s
	z = (z ^ (z >> 16)) * 0x85ebca6b
	z = (z ^ (z >> 13)) * 0xc2b2ae35
	return z ^ (z >> 16)
}

// StartCPUProfile enables CPU profiling into an in-memory buffer and writes
// the complete gzipped pprof protobuf atomically on stop, preventing truncated
// profiles if the process is terminated mid-run.
func StartCPUProfile(path string) func() {
	if path == "" {
		return func() {}
	}
	_ = os.Remove(path)
	var buf bytes.Buffer
	if err := pprof.StartCPUProfile(&buf); err != nil {
		fmt.Fprintf(os.Stderr, "cpuprofile start error: %v\n", err)
		return func() {}
	}
	return func() {
		pprof.StopCPUProfile()
		if buf.Len() > 0 {
			_ = os.WriteFile(path, buf.Bytes(), 0644)
		}
	}
}

// PrintTimings writes the canonical CHECKSUM / WARMUP_NS / ITER_NS lines.
func PrintTimings(checksum string, warmupNS []int64, iterNS []int64) {
	var b strings.Builder
	b.Grow(256)
	b.WriteString("CHECKSUM=")
	b.WriteString(checksum)
	b.WriteString("\nWARMUP_NS=")
	for i, ns := range warmupNS {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.FormatInt(ns, 10))
	}
	b.WriteString("\nITER_NS=")
	for i, ns := range iterNS {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.FormatInt(ns, 10))
	}
	b.WriteByte('\n')
	_, _ = os.Stdout.WriteString(b.String())
}

// ParseFlagValue supports both `--name val` and `--name=val`.
func ParseFlagValue(args []string, idx int, name string) (string, int, bool) {
	a := args[idx]
	if a == name {
		if idx+1 < len(args) {
			return args[idx+1], idx + 1, true
		}
		return "", idx, false
	}
	prefix := name + "="
	if strings.HasPrefix(a, prefix) {
		return a[len(prefix):], idx, true
	}
	return "", idx, false
}
