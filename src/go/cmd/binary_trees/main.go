package main

import (
	"fmt"
	"os"
	"strconv"
	"unsafe"

	"lang-bench/internal/benchutil"
)

// Pointer-free 8-byte Node stored in a flat bump arena (noscan -> zero GC mark/write-barrier overhead).
type node struct {
	left  int32
	right int32
}

type arena struct {
	buf  []node
	base unsafe.Pointer
	pos  int32
}

func newArena(maxNodes int) arena {
	// Index 0 is reserved as sentinel nil leaf; nodes are allocated at 1..maxNodes.
	buf := make([]node, maxNodes+1)
	return arena{
		buf:  buf,
		base: unsafe.Pointer(&buf[0]),
		pos:  1,
	}
}

func (a *arena) reset() {
	a.pos = 1
}

// makeTree builds a complete binary tree of given depth in the bump arena.
// Bottom 2 levels (depth 0, 1, 2) are unrolled inline to eliminate 87.5% of recursive calls.
func makeTree(a *arena, depth int) int32 {
	if depth == 2 {
		idx := a.pos
		a.pos = idx + 7
		base := a.base
		*(*node)(unsafe.Add(base, uintptr(idx)*8)) = node{idx + 1, idx + 4}
		*(*node)(unsafe.Add(base, uintptr(idx+1)*8)) = node{idx + 2, idx + 3}
		*(*node)(unsafe.Add(base, uintptr(idx+2)*8)) = node{0, 0}
		*(*node)(unsafe.Add(base, uintptr(idx+3)*8)) = node{0, 0}
		*(*node)(unsafe.Add(base, uintptr(idx+4)*8)) = node{idx + 5, idx + 6}
		*(*node)(unsafe.Add(base, uintptr(idx+5)*8)) = node{0, 0}
		*(*node)(unsafe.Add(base, uintptr(idx+6)*8)) = node{0, 0}
		return idx
	}
	if depth == 1 {
		idx := a.pos
		a.pos = idx + 3
		base := a.base
		*(*node)(unsafe.Add(base, uintptr(idx)*8)) = node{idx + 1, idx + 2}
		*(*node)(unsafe.Add(base, uintptr(idx+1)*8)) = node{0, 0}
		*(*node)(unsafe.Add(base, uintptr(idx+2)*8)) = node{0, 0}
		return idx
	}
	if depth == 0 {
		idx := a.pos
		a.pos = idx + 1
		*(*node)(unsafe.Add(a.base, uintptr(idx)*8)) = node{0, 0}
		return idx
	}
	idx := a.pos
	a.pos = idx + 1
	l := makeTree(a, depth-1)
	r := makeTree(a, depth-1)
	*(*node)(unsafe.Add(a.base, uintptr(idx)*8)) = node{l, r}
	return idx
}

// checkTree traverses every node in the tree via left/right indices, unrolling 1 level to halve call frames.
func checkTree(base unsafe.Pointer, idx int32) int64 {
	n := *(*node)(unsafe.Add(base, uintptr(idx)*8))
	if n.left == 0 {
		return 1
	}
	ln := *(*node)(unsafe.Add(base, uintptr(n.left)*8))
	rn := *(*node)(unsafe.Add(base, uintptr(n.right)*8))
	var sum int64 = 3
	if ln.left != 0 {
		sum += checkTree(base, ln.left) + checkTree(base, ln.right)
	}
	if rn.left != 0 {
		sum += checkTree(base, rn.left) + checkTree(base, rn.right)
	}
	return sum
}

func runBinaryTrees(maxDepth int) int64 {
	const minDepth = 4
	if maxDepth < minDepth+2 {
		maxDepth = minDepth + 2
	}
	stretchDepth := maxDepth + 1

	stretchArena := newArena((1 << (stretchDepth + 1)) - 1)
	stretchRoot := makeTree(&stretchArena, stretchDepth)
	total := checkTree(stretchArena.base, stretchRoot)
	stretchArena = arena{}

	longArena := newArena((1 << (maxDepth + 1)) - 1)
	longLived := makeTree(&longArena, maxDepth)

	scratch := newArena((1 << (maxDepth + 1)) - 1)
	for depth := minDepth; depth <= maxDepth; depth += 2 {
		iterations := 1 << (maxDepth - depth + minDepth)
		var sum int64
		for i := 0; i < iterations; i++ {
			scratch.reset()
			root := makeTree(&scratch, depth)
			sum += checkTree(scratch.base, root)
		}
		total += sum
	}

	total += checkTree(longArena.base, longLived)
	return total
}

func main() {
	warmup := 2
	iters := 5
	depth := 21
	cpuprofile := ""

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--warmup"); ok {
			warmup, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--iters"); ok {
			iters, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--depth"); ok {
			depth, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--cpuprofile"); ok {
			cpuprofile = v
			i = ni
		}
	}

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)
	var total int64

	for w := 0; w < warmup; w++ {
		t0 := benchutil.NowNS()
		total = runBinaryTrees(depth)
		wNS[w] = benchutil.NowNS() - t0
	}
	for it := 0; it < iters; it++ {
		t0 := benchutil.NowNS()
		total = runBinaryTrees(depth)
		iNS[it] = benchutil.NowNS() - t0
	}

	stopProf()

	benchutil.PrintTimings(fmt.Sprintf("%d", total), wNS, iNS)
}
