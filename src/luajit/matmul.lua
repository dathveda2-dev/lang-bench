package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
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

local function compute_rows(n, r0, r1, A, BT, C)
  local BS = 64
  for i0 = r0, r1 - 1, BS do
    local imax = math.min(i0 + BS, r1)
    for j0 = 0, n - 1, BS do
      local jmax = math.min(j0 + BS, n)
      for k0 = 0, n - 1, BS do
        local kmax = math.min(k0 + BS, n)
        for i = i0, imax - 1 do
          local ai = i * n
          for j = j0, jmax - 1 do
            local bj = j * n
            local sum = C[ai + j]
            local k = k0
            while k + 3 < kmax do
              sum = sum + A[ai + k] * BT[bj + k]
                        + A[ai + k + 1] * BT[bj + k + 1]
                        + A[ai + k + 2] * BT[bj + k + 2]
                        + A[ai + k + 3] * BT[bj + k + 3]
              k = k + 4
            end
            while k < kmax do
              sum = sum + A[ai + k] * BT[bj + k]
              k = k + 1
            end
            C[ai + j] = sum
          end
        end
      end
    end
  end
end

local function matmul_parallel(n, threads, A, BT, C, bytes)
  ffi.fill(C, bytes, 0)
  local rows_per = math.ceil(n / threads)
  local pids = {}
  for t = 0, threads - 1 do
    local r0 = t * rows_per
    local r1 = math.min(n, r0 + rows_per)
    if r0 < r1 then
      local pid = ffi.C.fork()
      if pid == 0 then
        compute_rows(n, r0, r1, A, BT, C)
        ffi.C._exit(0)
      else
        pids[#pids + 1] = pid
      end
    end
  end
  local status = ffi.new("int[1]")
  for i = 1, #pids do
    ffi.C.waitpid(pids[i], status, 0)
  end
end

local cfg = common.parse_flags({ warmup = 1, iters = 5, size = 2048, seed = 42, threads = 16 })
local n = cfg.size
local elems = n * n
local bytes = elems * 8

local A = ffi.cast("double*", ffi.C.mmap(nil, bytes, PROT_RW, MAP_SHARED_ANON, -1, 0))
local BT = ffi.cast("double*", ffi.C.mmap(nil, bytes, PROT_RW, MAP_SHARED_ANON, -1, 0))
local C = ffi.cast("double*", ffi.C.mmap(nil, bytes, PROT_RW, MAP_SHARED_ANON, -1, 0))

local bit = require("bit")
for i = 0, n - 1 do
  for j = 0, n - 1 do
    A[i * n + j] = (bit.band(i * 131 + j * 17 + cfg.seed, 1023) - 512) * (1.0 / 512.0)
    BT[j * n + i] = (bit.band(i * 37 + j * 197 + cfg.seed, 1023) - 512) * (1.0 / 512.0)
  end
end

local w_ns, i_ns = {}, {}
for w = 1, cfg.warmup do
  local t0 = common.now_ns()
  matmul_parallel(n, cfg.threads, A, BT, C, bytes)
  w_ns[w] = common.now_ns() - t0
end
for it = 1, cfg.iters do
  local t0 = common.now_ns()
  matmul_parallel(n, cfg.threads, A, BT, C, bytes)
  i_ns[it] = common.now_ns() - t0
end

local trace, sq = 0.0, 0.0
for i = 0, n - 1 do trace = trace + C[i * n + i] end
for k = 0, elems - 1 do sq = sq + C[k] * C[k] end
common.print_timings(string.format("%.6f %.6f", trace, math.sqrt(sq)), w_ns, i_ns)

ffi.C.munmap(A, bytes)
ffi.C.munmap(BT, bytes)
ffi.C.munmap(C, bytes)
