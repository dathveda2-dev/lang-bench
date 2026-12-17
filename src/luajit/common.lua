local ffi = require("ffi")
local bit = require("bit")

ffi.cdef[[
typedef struct { long tv_sec; long tv_nsec; } timespec_t;
int clock_gettime(int clk_id, timespec_t *tp);
]]

local CLOCK_MONOTONIC_RAW = 4
local ts = ffi.new("timespec_t")

local M = {}

function M.now_ns()
  ffi.C.clock_gettime(CLOCK_MONOTONIC_RAW, ts)
  return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec)
end

local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local function mul32(a, b)
  -- Exact 32-bit unsigned multiplication in LuaJIT (split 16-bit halves to avoid 53-bit double precision loss)
  local a_lo = band(a, 0xFFFF)
  local a_hi = rshift(a, 16)
  local b_lo = band(b, 0xFFFF)
  local b_hi = rshift(b, 16)
  local lo = a_lo * b_lo
  local hi = (a_hi * b_lo + a_lo * b_hi) % 65536
  return bit.tobit(lo + hi * 65536)
end
M.mul32 = mul32

function M.splitmix32(box)
  local s = bit.tobit(box[0] + 0x9e3779b9)
  box[0] = s
  local z = s
  z = mul32(bxor(z, rshift(z, 16)), 0x85ebca6b)
  z = mul32(bxor(z, rshift(z, 13)), 0xc2b2ae35)
  z = bxor(z, rshift(z, 16))
  if z < 0 then return z + 4294967296 end
  return z
end

function M.parse_flags(defaults)
  local out = {}
  for k, v in pairs(defaults) do out[k] = v end
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a:sub(1, 2) == "--" and i + 1 <= #arg then
      local k = a:sub(3)
      local v = arg[i + 1]
      if type(defaults[k]) == "number" then out[k] = tonumber(v) else out[k] = v end
      i = i + 2
    else
      i = i + 1
    end
  end
  return out
end

function M.print_timings(checksum, w_ns, i_ns)
  io.write("CHECKSUM=", checksum, "\n")
  local ws = {}
  for i = 1, #w_ns do ws[i] = string.format("%.0f", w_ns[i]) end
  io.write("WARMUP_NS=", table.concat(ws, ","), "\n")
  local is = {}
  for i = 1, #i_ns do is[i] = string.format("%.0f", i_ns[i]) end
  io.write("ITER_NS=", table.concat(is, ","), "\n")
end

return M
