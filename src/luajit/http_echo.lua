package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local bit = require("bit")
local common = require("common")

ffi.cdef[[
typedef uint32_t socklen_t;
typedef struct {
  uint16_t sin_family;
  uint16_t sin_port;
  uint32_t sin_addr;
  uint8_t  sin_zero[8];
} sockaddr_in_t;
typedef union {
  void *ptr;
  int fd;
  uint32_t u32;
  uint64_t u64;
} epoll_data_t;
typedef struct __attribute__((packed)) {
  uint32_t events;
  epoll_data_t data;
} epoll_event_t;

int socket(int domain, int type, int protocol);
int setsockopt(int fd, int level, int optname, const void *optval, socklen_t optlen);
int bind(int fd, const void *addr, socklen_t addrlen);
int listen(int fd, int backlog);
int accept4(int fd, void *addr, socklen_t *addrlen, int flags);
long recv(int fd, void *buf, size_t len, int flags);
long send(int fd, const void *buf, size_t len, int flags);
int close(int fd);
int epoll_create1(int flags);
int epoll_ctl(int epfd, int op, int fd, epoll_event_t *event);
int epoll_wait(int epfd, epoll_event_t *events, int maxevents, int timeout);
int fork(void);
int waitpid(int pid, int *status, int options);
int pipe(int fds[2]);
long read(int fd, void *buf, size_t count);
long write(int fd, const void *buf, size_t count);
void _exit(int status);
void *memmove(void *dest, const void *src, size_t n);
]]

local AF_INET = 2
local SOCK_STREAM = 1
local SOCK_NONBLOCK = 0x800
local SOCK_CLOEXEC = 0x80000
local SOL_SOCKET = 1
local SO_REUSEADDR = 2
local SO_REUSEPORT = 15
local IPPROTO_TCP = 6
local TCP_NODELAY = 1
local EPOLL_CLOEXEC = 0x80000
local EPOLL_CTL_ADD = 1
local EPOLL_CTL_DEL = 2
local EPOLLIN = 0x001
local EPOLLERR = 0x008
local EPOLLHUP = 0x010
local EPOLLRDHUP = 0x2000
local MSG_NOSIGNAL = 0x4000
local EAGAIN = 11

local function htons(p)
  return bit.bor(bit.lshift(bit.band(p, 0xFF), 8), bit.rshift(bit.band(p, 0xFF00), 8))
end

local function worker_loop(port, ready_wfd)
  local lfd = ffi.C.socket(AF_INET, bit.bor(SOCK_STREAM, SOCK_NONBLOCK, SOCK_CLOEXEC), 0)
  local one = ffi.new("int[1]", 1)
  ffi.C.setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, one, 4)
  ffi.C.setsockopt(lfd, SOL_SOCKET, SO_REUSEPORT, one, 4)
  ffi.C.setsockopt(lfd, IPPROTO_TCP, TCP_NODELAY, one, 4)

  local addr = ffi.new("sockaddr_in_t")
  addr.sin_family = AF_INET
  addr.sin_port = htons(port)
  addr.sin_addr = 0x0100007F -- 127.0.0.1 in network byte order (little endian host)
  assert(ffi.C.bind(lfd, addr, ffi.sizeof(addr)) == 0, "bind failed")
  assert(ffi.C.listen(lfd, 4096) == 0, "listen failed")

  local ep = ffi.C.epoll_create1(EPOLL_CLOEXEC)
  local ev = ffi.new("epoll_event_t")
  ev.events = EPOLLIN
  ev.data.fd = lfd
  ffi.C.epoll_ctl(ep, EPOLL_CTL_ADD, lfd, ev)

  local ok_byte = ffi.new("uint8_t[1]", 1)
  ffi.C.write(ready_wfd, ok_byte, 1)
  ffi.C.close(ready_wfd)

  local events = ffi.new("epoll_event_t[256]")
  local rbufs = {}
  local rlens = {}
  local tmp = ffi.new("char[2048]")

  while true do
    local nfds = ffi.C.epoll_wait(ep, events, 256, 1000)
    if nfds < 0 then break end
    for i = 0, nfds - 1 do
      local fd = events[i].data.fd
      local ef = events[i].events
      if fd == lfd then
        while true do
          local cfd = ffi.C.accept4(lfd, nil, nil, bit.bor(SOCK_NONBLOCK, SOCK_CLOEXEC))
          if cfd < 0 then break end
          ffi.C.setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, one, 4)
          rbufs[cfd] = ""
          local cev = ffi.new("epoll_event_t")
          cev.events = bit.bor(EPOLLIN, EPOLLRDHUP)
          cev.data.fd = cfd
          ffi.C.epoll_ctl(ep, EPOLL_CTL_ADD, cfd, cev)
        end
      elseif bit.band(ef, bit.bor(EPOLLERR, EPOLLHUP, EPOLLRDHUP)) ~= 0 then
        ffi.C.epoll_ctl(ep, EPOLL_CTL_DEL, fd, nil)
        ffi.C.close(fd)
        rbufs[fd] = nil
      else
        local closed = false
        while true do
          local n = ffi.C.recv(fd, tmp, 2048, 0)
          if n > 0 then
            rbufs[fd] = (rbufs[fd] or "") .. ffi.string(tmp, n)
          elseif n < 0 and ffi.errno() == EAGAIN then
            break
          else
            closed = true
            break
          end
        end
        if closed then
          ffi.C.epoll_ctl(ep, EPOLL_CTL_DEL, fd, nil)
          ffi.C.close(fd)
          rbufs[fd] = nil
        else
          local buf = rbufs[fd]
          while buf and #buf > 0 do
            local he = buf:find("\r\n\r\n", 1, true)
            if not he then break end
            local hdr = buf:sub(1, he - 1)
            local cl = tonumber(hdr:match("[Cc]ontent%-[Ll]ength:%s*(%d+)")) or 0
            local total = he + 3 + cl
            if #buf < total then break end
            local body = buf:sub(he + 4, total)
            local seq = tonumber(body:match('"seq"%s*:%s*(%d+)')) or 0
            local val = tonumber(body:match('"val"%s*:%s*(%d+)')) or 0
            local j = string.format('{"seq":%.0f,"val":%.0f,"ok":true}', seq, val * 2)
            local resp = string.format(
              "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: keep-alive\r\nContent-Length: %d\r\n\r\n%s",
              #j, j
            )
            local off, rlen = 0, #resp
            local rptr = ffi.cast("const char*", resp)
            while off < rlen do
              local s = ffi.C.send(fd, rptr + off, rlen - off, MSG_NOSIGNAL)
              if s > 0 then off = off + tonumber(s)
              elseif s < 0 and ffi.errno() == EAGAIN then
              else closed = true; break end
            end
            if closed then
              ffi.C.epoll_ctl(ep, EPOLL_CTL_DEL, fd, nil)
              ffi.C.close(fd)
              rbufs[fd] = nil
              break
            end
            buf = buf:sub(total + 1)
          end
          if not closed then rbufs[fd] = buf end
        end
      end
    end
  end
  ffi.C._exit(0)
end

local cfg = common.parse_flags({ port = 18080, threads = 12 })
local pfd = ffi.new("int[2]")
assert(ffi.C.pipe(pfd) == 0)
local pids = {}
for _ = 1, cfg.threads do
  local pid = ffi.C.fork()
  if pid == 0 then
    ffi.C.close(pfd[0])
    worker_loop(cfg.port, pfd[1])
  else
    pids[#pids + 1] = pid
  end
end
ffi.C.close(pfd[1])
local b = ffi.new("uint8_t[1]")
for _ = 1, cfg.threads do ffi.C.read(pfd[0], b, 1) end
ffi.C.close(pfd[0])
io.write("READY ", cfg.port, "\n")
io.flush()

local status = ffi.new("int[1]")
for i = 1, #pids do ffi.C.waitpid(pids[i], status, 0) end
