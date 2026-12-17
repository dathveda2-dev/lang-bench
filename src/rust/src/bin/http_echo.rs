use socket2::{Domain, Protocol, Socket, Type};
use std::io::Write;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Arc, Barrier};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

#[global_allocator]
static GLOBAL: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

#[inline]
fn find_subslice(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

#[inline]
fn parse_u64_field(body: &[u8], key: &[u8]) -> Option<u64> {
    let mut pos = find_subslice(body, key)? + key.len();
    while pos < body.len() && matches!(body[pos], b' ' | b':' | b'\t') {
        pos += 1;
    }
    if pos >= body.len() || !body[pos].is_ascii_digit() {
        return None;
    }
    let mut v = 0u64;
    while pos < body.len() && body[pos].is_ascii_digit() {
        v = v * 10 + (body[pos] - b'0') as u64;
        pos += 1;
    }
    Some(v)
}

async fn handle_conn(mut stream: TcpStream) {
    let _ = stream.set_nodelay(true);
    let mut rbuf = [0u8; 2048];
    let mut rlen = 0usize;
    let mut wbuf = Vec::with_capacity(256);

    loop {
        match stream.read(&mut rbuf[rlen..]).await {
            Ok(0) | Err(_) => return,
            Ok(n) => rlen += n,
        }

        loop {
            let Some(hdr_end) = find_subslice(&rbuf[..rlen], b"\r\n\r\n") else {
                break;
            };
            let hdr = &rbuf[..hdr_end];
            let mut cl = 0usize;
            let mut pos = 0;
            while pos < hdr.len() {
                let line_end = find_subslice(&hdr[pos..], b"\r\n").map(|x| pos + x).unwrap_or(hdr.len());
                let line = &hdr[pos..line_end];
                if line.len() > 15 && line[..15].eq_ignore_ascii_case(b"Content-Length:") {
                    if let Ok(s) = std::str::from_utf8(&line[15..]) {
                        cl = s.trim().parse().unwrap_or(0);
                    }
                    break;
                }
                if line_end >= hdr.len() { break; }
                pos = line_end + 2;
            }
            let total_len = hdr_end + 4 + cl;
            if rlen < total_len { break; }

            let body = &rbuf[hdr_end + 4..total_len];
            let seq = parse_u64_field(body, b"\"seq\"").unwrap_or(0);
            let val = parse_u64_field(body, b"\"val\"").unwrap_or(0);

            let mut jbuf = [0u8; 96];
            let jlen = {
                let mut cur = std::io::Cursor::new(&mut jbuf[..]);
                let _ = write!(cur, "{{\"seq\":{seq},\"val\":{},\"ok\":true}}", val * 2);
                cur.position() as usize
            };

            wbuf.clear();
            let _ = write!(
                wbuf,
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: {jlen}\r\n\r\n"
            );
            wbuf.extend_from_slice(&jbuf[..jlen]);

            if stream.write_all(&wbuf).await.is_err() {
                return;
            }

            let rem = rlen - total_len;
            if rem > 0 {
                rbuf.copy_within(total_len..rlen, 0);
            }
            rlen = rem;
        }
    }
}

fn bind_reuseport(port: u16) -> std::net::TcpListener {
    let sock = Socket::new(Domain::IPV4, Type::STREAM, Some(Protocol::TCP)).unwrap();
    sock.set_reuse_address(true).unwrap();
    sock.set_reuse_port(true).unwrap();
    sock.set_nodelay(true).unwrap();
    sock.set_nonblocking(true).unwrap();
    let addr = SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port));
    sock.bind(&addr.into()).unwrap();
    sock.listen(4096).unwrap();
    sock.into()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut port, mut threads) = (18080u16, 12usize);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--port" => { port = args[i + 1].parse().unwrap(); i += 2; }
            "--threads" => { threads = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }

    let bar = Arc::new(Barrier::new(threads + 1));
    let mut handles = Vec::with_capacity(threads);
    for _ in 0..threads {
        let b = Arc::clone(&bar);
        handles.push(std::thread::spawn(move || {
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            let local = tokio::task::LocalSet::new();
            rt.block_on(local.run_until(async move {
                let listener = TcpListener::from_std(bind_reuseport(port)).unwrap();
                b.wait();
                loop {
                    match listener.accept().await {
                        Ok((stream, _)) => {
                            tokio::task::spawn_local(handle_conn(stream));
                        }
                        Err(_) => break,
                    }
                }
            }));
        }));
    }

    bar.wait();
    println!("READY {port}");
    let _ = std::io::stdout().flush();

    for h in handles {
        let _ = h.join();
    }
}
