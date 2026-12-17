package main

import (
	"bytes"
	"context"
	"fmt"
	"net"
	"os"
	"os/signal"
	"runtime"
	"strconv"
	"sync"
	"syscall"

	"lang-bench/internal/benchutil"
)

const respHdrPrefix = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: "

var (
	crlf2      = []byte("\r\n\r\n")
	crlf       = []byte("\r\n")
	seqKey     = []byte(`"seq"`)
	valKey     = []byte(`"val"`)
	bodyPrefix = []byte(`{"seq":`)
	bodyMid    = []byte(`,"val":`)
	bodySuffix = []byte(`,"ok":true}`)
)

type connBuf struct {
	rbuf [4096]byte
	wbuf [512]byte
	body [128]byte
}

var bufPool = sync.Pool{
	New: func() any {
		b := new(connBuf)
		copy(b.wbuf[:], respHdrPrefix)
		copy(b.body[:], bodyPrefix)
		return b
	},
}

func parseU64Field(body []byte, key []byte) (uint64, bool) {
	idx := bytes.Index(body, key)
	if idx < 0 {
		return 0, false
	}
	p := idx + len(key)
	n := len(body)
	for p < n && (body[p] == ' ' || body[p] == ':' || body[p] == '\t') {
		p++
	}
	if p >= n || body[p] < '0' || body[p] > '9' {
		return 0, false
	}
	var v uint64
	for p < n {
		d := body[p] - '0'
		if d > 9 {
			break
		}
		v = v*10 + uint64(d)
		p++
	}
	return v, true
}

func parseContentLength(hdr []byte) int {
	p := 0
	n := len(hdr)
	for p < n {
		if n-p >= 15 && (hdr[p] == 'C' || hdr[p] == 'c') &&
			(hdr[p+1] == 'o' || hdr[p+1] == 'O') &&
			(hdr[p+7] == '-' && (hdr[p+8] == 'L' || hdr[p+8] == 'l')) &&
			hdr[p+14] == ':' {
			// Verify full case-insensitive "Content-Length:"
			q := p + 15
			for q < n && (hdr[q] == ' ' || hdr[q] == '\t') {
				q++
			}
			cl := 0
			for q < n {
				d := hdr[q] - '0'
				if d > 9 {
					break
				}
				cl = cl*10 + int(d)
				q++
			}
			return cl
		}
		nl := bytes.Index(hdr[p:], crlf)
		if nl < 0 {
			break
		}
		p += nl + 2
	}
	return 0
}

func handleConn(c *net.TCPConn) {
	_ = c.SetNoDelay(true)
	cb := bufPool.Get().(*connBuf)
	defer func() {
		bufPool.Put(cb)
		_ = c.Close()
	}()

	rbuf := cb.rbuf[:]
	rlen := 0

	for {
		if rlen == len(rbuf) {
			return
		}
		n, err := c.Read(rbuf[rlen:])
		if n > 0 {
			rlen += n
		}
		if err != nil {
			return
		}

		for rlen > 0 {
			hdrIdx := bytes.Index(rbuf[:rlen], crlf2)
			if hdrIdx < 0 {
				break
			}
			cl := parseContentLength(rbuf[:hdrIdx])
			hdrLen := hdrIdx + 4
			totalLen := hdrLen + cl
			if rlen < totalLen {
				break
			}

			reqBody := rbuf[hdrLen:totalLen]
			seq, _ := parseU64Field(reqBody, seqKey)
			val, _ := parseU64Field(reqBody, valKey)

			// Build JSON body into pre-initialized cb.body (starts with `{"seq":`)
			body := cb.body[:len(bodyPrefix)]
			body = strconv.AppendUint(body, seq, 10)
			body = append(body, bodyMid...)
			body = strconv.AppendUint(body, val*2, 10)
			body = append(body, bodySuffix...)

			// Build HTTP response into pre-initialized cb.wbuf (starts with respHdrPrefix)
			w := cb.wbuf[:len(respHdrPrefix)]
			w = strconv.AppendInt(w, int64(len(body)), 10)
			w = append(w, crlf2...)
			w = append(w, body...)

			off := 0
			for off < len(w) {
				wn, werr := c.Write(w[off:])
				if werr != nil {
					return
				}
				off += wn
			}

			rem := rlen - totalLen
			if rem > 0 {
				copy(rbuf, rbuf[totalLen:rlen])
			}
			rlen = rem
		}
	}
}

func main() {
	port := 18080
	threads := 12

	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		if v, ni, ok := benchutil.ParseFlagValue(args, i, "--port"); ok {
			port, _ = strconv.Atoi(v)
			i = ni
		} else if v, ni, ok := benchutil.ParseFlagValue(args, i, "--threads"); ok {
			threads, _ = strconv.Atoi(v)
			i = ni
		}
	}

	if threads > 0 {
		runtime.GOMAXPROCS(threads)
	}

	lc := net.ListenConfig{
		Control: func(network, address string, c syscall.RawConn) error {
			var cerr error
			_ = c.Control(func(fd uintptr) {
				cerr = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_REUSEADDR, 1)
			})
			return cerr
		},
	}

	ln, err := lc.Listen(context.Background(), "tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		fmt.Fprintf(os.Stderr, "listen error: %v\n", err)
		os.Exit(1)
	}
	tcpLn := ln.(*net.TCPListener)

	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sigCh
		_ = tcpLn.Close()
	}()

	_, _ = fmt.Fprintf(os.Stdout, "READY %d\n", port)

	for {
		conn, err := tcpLn.AcceptTCP()
		if err != nil {
			return
		}
		go handleConn(conn)
	}
}
