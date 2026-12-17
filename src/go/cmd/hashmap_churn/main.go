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

// Peak Go 1.27 SwissTable using hardware archsimd.Uint8x16 (16-way VPCMPEQB + VPMOVMSKB + TZCNT)
// and pointer-free noscan slices (zero GC write barriers).

const (
	ctrlEmpty   uint8 = 0x80
	ctrlDeleted uint8 = 0xFE
	strPoolN          = 262144
)

func hashU64(k uint64) uint64 {
	k ^= k >> 33
	k *= 0xff51afd7ed558ccd
	k ^= k >> 33
	k *= 0xc4ceb9fe1a85ec53
	return k ^ (k >> 33)
}

func hashBytes(ptr unsafe.Pointer, length uint32) uint64 {
	var h uint64 = 0xcbf29ce484222325
	for i := uintptr(0); i < uintptr(length); i++ {
		h ^= uint64(*(*byte)(unsafe.Add(ptr, i)))
		h *= 0x100000001b3
	}
	return h ^ (h >> 32)
}

func bytesEqualFast(a, b unsafe.Pointer, length uint32) bool {
	if length >= 8 {
		if *(*uint64)(a) != *(*uint64)(b) {
			return false
		}
		// Compare trailing 8 bytes overlapping (safe because length >= 8)
		off := uintptr(length - 8)
		return *(*uint64)(unsafe.Add(a, off)) == *(*uint64)(unsafe.Add(b, off))
	}
	for i := uintptr(0); i < uintptr(length); i++ {
		if *(*byte)(unsafe.Add(a, i)) != *(*byte)(unsafe.Add(b, i)) {
			return false
		}
	}
	return true
}

// ---- SwissTable u64 -> u32 ----

type u64Slot struct {
	key uint64
	val uint32
	_   uint32
}

type u64Map struct {
	ctrl       []uint8
	slots      []u64Slot
	ctrlBase   unsafe.Pointer
	slotsBase  unsafe.Pointer
	mask       uintptr
	cap        uintptr
	length     uintptr
	growthLeft uintptr
}

func fillCtrlEmpty(ctrl []uint8) {
	v := archsimd.BroadcastUint8x32(ctrlEmpty)
	base := unsafe.Pointer(&ctrl[0])
	n := uintptr(len(ctrl))
	var i uintptr
	for ; i+32 <= n; i += 32 {
		v.StoreArray((*[32]uint8)(unsafe.Add(base, i)))
	}
	for ; i < n; i++ {
		*(*uint8)(unsafe.Add(base, i)) = ctrlEmpty
	}
	archsimd.ClearAVXUpperBits()
}

func newU64Map(capacity uintptr) u64Map {
	ctrl := make([]uint8, capacity+16)
	fillCtrlEmpty(ctrl)
	slots := make([]u64Slot, capacity)
	return u64Map{
		ctrl:       ctrl,
		slots:      slots,
		ctrlBase:   unsafe.Pointer(&ctrl[0]),
		slotsBase:  unsafe.Pointer(&slots[0]),
		mask:       capacity - 1,
		cap:        capacity,
		length:     0,
		growthLeft: (capacity * 7) / 8,
	}
}

func (m *u64Map) setCtrl(i uintptr, c uint8) {
	*(*uint8)(unsafe.Add(m.ctrlBase, i)) = c
	if i < 16 {
		*(*uint8)(unsafe.Add(m.ctrlBase, i+m.cap)) = c
	}
}

func (m *u64Map) rehash(newCap uintptr) {
	nm := newU64Map(newCap)
	for i := uintptr(0); i < m.cap; i++ {
		if *(*uint8)(unsafe.Add(m.ctrlBase, i)) < 0x80 {
			s := (*u64Slot)(unsafe.Add(m.slotsBase, i*16))
			nm.insert(s.key, s.val)
		}
	}
	*m = nm
}

func (m *u64Map) insert(key uint64, val uint32) {
	if m.growthLeft == 0 {
		next := m.cap
		if m.length*2 > m.cap {
			next = m.cap * 2
		}
		m.rehash(next)
	}
	h := hashU64(key)
	h2 := uint8(h & 0x7F)
	vh2 := archsimd.BroadcastUint8x16(h2)
	vEmpty := archsimd.BroadcastUint8x16(ctrlEmpty)
	vDeleted := archsimd.BroadcastUint8x16(ctrlDeleted)
	pos := uintptr(h>>7) & m.mask
	firstDel := ^uintptr(0)

	for {
		g := archsimd.LoadUint8x16Array((*[16]uint8)(unsafe.Add(m.ctrlBase, pos)))
		match := g.Equal(vh2).ToBits()
		for match != 0 {
			bit := uintptr(bits.TrailingZeros16(match))
			idx := (pos + bit) & m.mask
			s := (*u64Slot)(unsafe.Add(m.slotsBase, idx*16))
			if s.key == key {
				s.val = val
				return
			}
			match &= match - 1
		}
		empty := g.Equal(vEmpty).ToBits()
		if firstDel == ^uintptr(0) {
			if del := g.Equal(vDeleted).ToBits(); del != 0 {
				firstDel = (pos + uintptr(bits.TrailingZeros16(del))) & m.mask
			}
		}
		if empty != 0 {
			target := firstDel
			if target == ^uintptr(0) {
				target = (pos + uintptr(bits.TrailingZeros16(empty))) & m.mask
			}
			if *(*uint8)(unsafe.Add(m.ctrlBase, target)) == ctrlEmpty {
				m.growthLeft--
			}
			m.setCtrl(target, h2)
			s := (*u64Slot)(unsafe.Add(m.slotsBase, target*16))
			s.key = key
			s.val = val
			m.length++
			return
		}
		pos = (pos + 16) & m.mask
	}
}

func (m *u64Map) get(key uint64) (uint32, bool) {
	h := hashU64(key)
	h2 := uint8(h & 0x7F)
	vh2 := archsimd.BroadcastUint8x16(h2)
	vEmpty := archsimd.BroadcastUint8x16(ctrlEmpty)
	pos := uintptr(h>>7) & m.mask

	for {
		g := archsimd.LoadUint8x16Array((*[16]uint8)(unsafe.Add(m.ctrlBase, pos)))
		match := g.Equal(vh2).ToBits()
		for match != 0 {
			bit := uintptr(bits.TrailingZeros16(match))
			idx := (pos + bit) & m.mask
			s := (*u64Slot)(unsafe.Add(m.slotsBase, idx*16))
			if s.key == key {
				return s.val, true
			}
			match &= match - 1
		}
		if g.Equal(vEmpty).ToBits() != 0 {
			return 0, false
		}
		pos = (pos + 16) & m.mask
	}
}

func (m *u64Map) delete(key uint64) {
	h := hashU64(key)
	h2 := uint8(h & 0x7F)
	vh2 := archsimd.BroadcastUint8x16(h2)
	vEmpty := archsimd.BroadcastUint8x16(ctrlEmpty)
	pos := uintptr(h>>7) & m.mask

	for {
		g := archsimd.LoadUint8x16Array((*[16]uint8)(unsafe.Add(m.ctrlBase, pos)))
		match := g.Equal(vh2).ToBits()
		for match != 0 {
			bit := uintptr(bits.TrailingZeros16(match))
			idx := (pos + bit) & m.mask
			s := (*u64Slot)(unsafe.Add(m.slotsBase, idx*16))
			if s.key == key {
				m.setCtrl(idx, ctrlDeleted)
				m.length--
				return
			}
			match &= match - 1
		}
		if g.Equal(vEmpty).ToBits() != 0 {
			return
		}
		pos = (pos + 16) & m.mask
	}
}

// ---- SwissTable string -> u32 ----

type strSlot struct {
	off    uint32
	length uint32
	val    uint32
	_      uint32
}

type strMap struct {
	ctrl       []uint8
	slots      []strSlot
	ctrlBase   unsafe.Pointer
	slotsBase  unsafe.Pointer
	poolBase   unsafe.Pointer
	mask       uintptr
	cap        uintptr
	length     uintptr
	growthLeft uintptr
}

func newStrMap(capacity uintptr, poolBase unsafe.Pointer) strMap {
	ctrl := make([]uint8, capacity+16)
	fillCtrlEmpty(ctrl)
	slots := make([]strSlot, capacity)
	return strMap{
		ctrl:       ctrl,
		slots:      slots,
		ctrlBase:   unsafe.Pointer(&ctrl[0]),
		slotsBase:  unsafe.Pointer(&slots[0]),
		poolBase:   poolBase,
		mask:       capacity - 1,
		cap:        capacity,
		length:     0,
		growthLeft: (capacity * 7) / 8,
	}
}

func (m *strMap) setCtrl(i uintptr, c uint8) {
	*(*uint8)(unsafe.Add(m.ctrlBase, i)) = c
	if i < 16 {
		*(*uint8)(unsafe.Add(m.ctrlBase, i+m.cap)) = c
	}
}

func (m *strMap) rehash(newCap uintptr) {
	nm := newStrMap(newCap, m.poolBase)
	for i := uintptr(0); i < m.cap; i++ {
		if *(*uint8)(unsafe.Add(m.ctrlBase, i)) < 0x80 {
			s := (*strSlot)(unsafe.Add(m.slotsBase, i*16))
			nm.insert(s.off, s.length, s.val)
		}
	}
	*m = nm
}

func (m *strMap) insert(off, kl, val uint32) {
	if m.growthLeft == 0 {
		next := m.cap
		if m.length*2 > m.cap {
			next = m.cap * 2
		}
		m.rehash(next)
	}
	kPtr := unsafe.Add(m.poolBase, uintptr(off))
	h := hashBytes(kPtr, kl)
	h2 := uint8(h & 0x7F)
	vh2 := archsimd.BroadcastUint8x16(h2)
	vEmpty := archsimd.BroadcastUint8x16(ctrlEmpty)
	vDeleted := archsimd.BroadcastUint8x16(ctrlDeleted)
	pos := uintptr(h>>7) & m.mask
	firstDel := ^uintptr(0)

	for {
		g := archsimd.LoadUint8x16Array((*[16]uint8)(unsafe.Add(m.ctrlBase, pos)))
		match := g.Equal(vh2).ToBits()
		for match != 0 {
			bit := uintptr(bits.TrailingZeros16(match))
			idx := (pos + bit) & m.mask
			s := (*strSlot)(unsafe.Add(m.slotsBase, idx*16))
			if s.length == kl && bytesEqualFast(unsafe.Add(m.poolBase, uintptr(s.off)), kPtr, kl) {
				s.val = val
				return
			}
			match &= match - 1
		}
		empty := g.Equal(vEmpty).ToBits()
		if firstDel == ^uintptr(0) {
			if del := g.Equal(vDeleted).ToBits(); del != 0 {
				firstDel = (pos + uintptr(bits.TrailingZeros16(del))) & m.mask
			}
		}
		if empty != 0 {
			target := firstDel
			if target == ^uintptr(0) {
				target = (pos + uintptr(bits.TrailingZeros16(empty))) & m.mask
			}
			if *(*uint8)(unsafe.Add(m.ctrlBase, target)) == ctrlEmpty {
				m.growthLeft--
			}
			m.setCtrl(target, h2)
			s := (*strSlot)(unsafe.Add(m.slotsBase, target*16))
			s.off = off
			s.length = kl
			s.val = val
			m.length++
			return
		}
		pos = (pos + 16) & m.mask
	}
}

func (m *strMap) get(off, kl uint32) (uint32, bool) {
	kPtr := unsafe.Add(m.poolBase, uintptr(off))
	h := hashBytes(kPtr, kl)
	h2 := uint8(h & 0x7F)
	vh2 := archsimd.BroadcastUint8x16(h2)
	vEmpty := archsimd.BroadcastUint8x16(ctrlEmpty)
	pos := uintptr(h>>7) & m.mask

	for {
		g := archsimd.LoadUint8x16Array((*[16]uint8)(unsafe.Add(m.ctrlBase, pos)))
		match := g.Equal(vh2).ToBits()
		for match != 0 {
			bit := uintptr(bits.TrailingZeros16(match))
			idx := (pos + bit) & m.mask
			s := (*strSlot)(unsafe.Add(m.slotsBase, idx*16))
			if s.length == kl && bytesEqualFast(unsafe.Add(m.poolBase, uintptr(s.off)), kPtr, kl) {
				return s.val, true
			}
			match &= match - 1
		}
		if g.Equal(vEmpty).ToBits() != 0 {
			return 0, false
		}
		pos = (pos + 16) & m.mask
	}
}

func (m *strMap) delete(off, kl uint32) {
	kPtr := unsafe.Add(m.poolBase, uintptr(off))
	h := hashBytes(kPtr, kl)
	h2 := uint8(h & 0x7F)
	vh2 := archsimd.BroadcastUint8x16(h2)
	vEmpty := archsimd.BroadcastUint8x16(ctrlEmpty)
	pos := uintptr(h>>7) & m.mask

	for {
		g := archsimd.LoadUint8x16Array((*[16]uint8)(unsafe.Add(m.ctrlBase, pos)))
		match := g.Equal(vh2).ToBits()
		for match != 0 {
			bit := uintptr(bits.TrailingZeros16(match))
			idx := (pos + bit) & m.mask
			s := (*strSlot)(unsafe.Add(m.slotsBase, idx*16))
			if s.length == kl && bytesEqualFast(unsafe.Add(m.poolBase, uintptr(s.off)), kPtr, kl) {
				m.setCtrl(idx, ctrlDeleted)
				m.length--
				return
			}
			match &= match - 1
		}
		if g.Equal(vEmpty).ToBits() != 0 {
			return
		}
		pos = (pos + 16) & m.mask
	}
}

type strPool struct {
	buf  []byte
	offs []uint32
	lens []uint32
}

func initStrPool(seed uint32) strPool {
	const hex = "0123456789abcdef"
	buf := make([]byte, strPoolN*16+16)
	offs := make([]uint32, strPoolN)
	lens := make([]uint32, strPoolN)

	st := seed ^ 0xCAFEBABE
	cur := uint32(0)
	for i := 0; i < strPoolN; i++ {
		r := benchutil.SplitMix32(&st)
		offs[i] = cur
		// Format "k_%08x_%x"
		buf[cur+0] = 'k'
		buf[cur+1] = '_'
		buf[cur+2] = hex[(r>>28)&0xF]
		buf[cur+3] = hex[(r>>24)&0xF]
		buf[cur+4] = hex[(r>>20)&0xF]
		buf[cur+5] = hex[(r>>16)&0xF]
		buf[cur+6] = hex[(r>>12)&0xF]
		buf[cur+7] = hex[(r>>8)&0xF]
		buf[cur+8] = hex[(r>>4)&0xF]
		buf[cur+9] = hex[r&0xF]
		buf[cur+10] = '_'
		low := i & 0xFF
		if low < 16 {
			buf[cur+11] = hex[low]
			lens[i] = 12
			cur += 13
		} else {
			buf[cur+11] = hex[low>>4]
			buf[cur+12] = hex[low&0xF]
			lens[i] = 13
			cur += 14
		}
	}
	return strPool{buf: buf, offs: offs, lens: lens}
}

func runChurn(ops int64, seed uint32, pool *strPool) uint32 {
	half := ops / 2
	st := seed
	var acc uint32

	// Phase A: u64 -> u32
	umap := newU64Map(1 << 19)
	for i := int64(0); i < half; i++ {
		r := benchutil.SplitMix32(&st)
		idx := r & 0x7FFFF
		key := (uint64(idx) << 20) | uint64(idx^0x5A5A5)
		act := (r >> 30) & 3
		if act < 2 {
			umap.insert(key, r)
		} else if act == 2 {
			if v, ok := umap.get(key); ok {
				acc += v
			}
		} else {
			umap.delete(key)
		}
	}
	for i := uintptr(0); i < umap.cap; i++ {
		if *(*uint8)(unsafe.Add(umap.ctrlBase, i)) < 0x80 {
			acc += (*u64Slot)(unsafe.Add(umap.slotsBase, i*16)).val
		}
	}

	// Phase B: short string -> u32
	poolBase := unsafe.Pointer(&pool.buf[0])
	offsBase := unsafe.Pointer(&pool.offs[0])
	lensBase := unsafe.Pointer(&pool.lens[0])
	smap := newStrMap(1<<18, poolBase)
	for i := int64(0); i < half; i++ {
		r := benchutil.SplitMix32(&st)
		idx := uintptr(r & 0x3FFFF)
		act := (r >> 30) & 3
		off := *(*uint32)(unsafe.Add(offsBase, idx*4))
		kl := *(*uint32)(unsafe.Add(lensBase, idx*4))
		if act < 2 {
			smap.insert(off, kl, r)
		} else if act == 2 {
			if v, ok := smap.get(off, kl); ok {
				acc += v
			}
		} else {
			smap.delete(off, kl)
		}
	}
	for i := uintptr(0); i < smap.cap; i++ {
		if *(*uint8)(unsafe.Add(smap.ctrlBase, i)) < 0x80 {
			acc += (*strSlot)(unsafe.Add(smap.slotsBase, i*16)).val
		}
	}

	return acc
}

func main() {
	warmup := 2
	iters := 5
	var ops int64 = 10000000
	var seed uint32 = 42
	cpuprofile := ""

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--warmup"); ok {
			warmup, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--iters"); ok {
			iters, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--ops"); ok {
			ops, _ = strconv.ParseInt(v, 10, 64)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--seed"); ok {
			s, _ := strconv.ParseUint(v, 10, 32)
			seed = uint32(s)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--cpuprofile"); ok {
			cpuprofile = v
			i = ni
		}
	}

	pool := initStrPool(seed)

	stopProf := benchutil.StartCPUProfile(cpuprofile)

	wNS := make([]int64, warmup)
	iNS := make([]int64, iters)
	var acc uint32

	for w := 0; w < warmup; w++ {
		t0 := benchutil.NowNS()
		acc = runChurn(ops, seed, &pool)
		wNS[w] = benchutil.NowNS() - t0
	}
	for it := 0; it < iters; it++ {
		t0 := benchutil.NowNS()
		acc = runChurn(ops, seed, &pool)
		iNS[it] = benchutil.NowNS() - t0
	}

	stopProf()

	benchutil.PrintTimings(fmt.Sprintf("%08x", acc), wNS, iNS)
}
