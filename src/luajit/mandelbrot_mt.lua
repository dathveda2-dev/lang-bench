package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local bit = require("bit")
local common = require("common")

ffi.cdef[[
void *mmap(void *addr, size_t length, int prot, int flags, int fd, long offset);
int munmap(void *addr, size_t length);
int fork(void);
int waitpid(int pid, int *status, int options);
void _exit(int status);
]]

local PROT_RW = 3
local MAP_SHARED_ANON = 0x21
local bor, bxor, lshift = bit.bor, bit.bxor, bit.lshift
local mul32 = common.mul32

local function worker_rows(tid, threads, size, row_bytes, inv_n, cr_tbl, out)
  for y = tid, size - 1, threads do
    local ci = y * inv_n - 1.0
    local base = y * row_bytes
    for xb = 0, row_bytes - 1 do
      local byte = 0
      local x0 = lshift(xb, 3)
      for b = 0, 7 do
        local cr = cr_tbl[x0 + b]
        local zr, zi = cr, ci
        local tr, ti = zr * zr, zi * zi
        for _ = 1, 49 do
          if tr + ti > 4.0 then break end
          zi = 2.0 * zr * zi + ci
          zr = tr - ti + cr
          tr = zr * zr
          ti = zi * zi
        end
        byte = bor(lshift(byte, 1), (tr + ti <= 4.0) and 1 or 0)
      end
      out[base + xb] = byte
    end
  end
end

local function run_mandelbrot(size, threads, cr_tbl, out)
  local row_bytes = size / 8
  local inv_n = 2.0 / size
  local pids = {}
  for t = 0, threads - 1 do
    local pid = ffi.C.fork()
    if pid == 0 then
      worker_rows(t, threads, size, row_bytes, inv_n, cr_tbl, out)
      ffi.C._exit(0)
    else
      pids[#pids + 1] = pid
    end
  end
  local status = ffi.new("int[1]")
  for i = 1, #pids do ffi.C.waitpid(pids[i], status, 0) end

  local total = size * row_bytes
  local h = bit.tobit(0x811c9dc5)
  for i = 0, total - 1 do
    h = mul32(bxor(h, out[i]), 0x01000193)
  end
  return bit.tohex(h, 8)
end

local cfg = common.parse_flags({ warmup = 1, iters = 5, size = 16000, threads = 16 })
local size = cfg.size
local total_bytes = size * (size / 8)
local out = ffi.cast("uint8_t*", ffi.C.mmap(nil, total_bytes, PROT_RW, MAP_SHARED_ANON, -1, 0))
local cr_tbl = ffi.new("double[?]", size)
local inv_n = 2.0 / size
for x = 0, size - 1 do cr_tbl[x] = x * inv_n - 1.5 end

local w_ns, i_ns = {}, {}
local chk = ""
for w = 1, cfg.warmup do
  local t0 = common.now_ns()
  chk = run_mandelbrot(size, cfg.threads, cr_tbl, out)
  w_ns[w] = common.now_ns() - t0
end
for it = 1, cfg.iters do
  local t0 = common.now_ns()
  chk = run_mandelbrot(size, cfg.threads, cr_tbl, out)
  i_ns[it] = common.now_ns() - t0
end
common.print_timings(chk, w_ns, i_ns)
ffi.C.munmap(out, total_bytes)
