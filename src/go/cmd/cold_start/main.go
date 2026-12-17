package main

import (
	"os"
	"syscall"
)

func main() {
	var seed uint32 = 42
	if len(os.Args) > 1 {
		s := os.Args[1]
		var v uint32
		for i := 0; i < len(s); i++ {
			c := s[i]
			if c < '0' || c > '9' {
				break
			}
			v = v*10 + uint32(c-'0')
		}
		seed = v
	}

	var h uint32 = 0x811c9dc5
	for i := uint32(0); i < 10000; i++ {
		b := uint8(((seed*31 + i*17) ^ (i >> 3)) & 0xFF)
		h ^= uint32(b)
		h *= 0x01000193
	}

	const hex = "0123456789abcdef"
	var out [18]byte
	out[0] = 'C'
	out[1] = 'H'
	out[2] = 'E'
	out[3] = 'C'
	out[4] = 'K'
	out[5] = 'S'
	out[6] = 'U'
	out[7] = 'M'
	out[8] = '='
	out[9] = hex[(h>>28)&0xF]
	out[10] = hex[(h>>24)&0xF]
	out[11] = hex[(h>>20)&0xF]
	out[12] = hex[(h>>16)&0xF]
	out[13] = hex[(h>>12)&0xF]
	out[14] = hex[(h>>8)&0xF]
	out[15] = hex[(h>>4)&0xF]
	out[16] = hex[h&0xF]
	out[17] = '\n'
	_, _ = syscall.Write(1, out[:])
}
