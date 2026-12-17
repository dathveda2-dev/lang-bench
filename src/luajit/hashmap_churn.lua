package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local bit = require("bit")
local common = require("common")

ffi.cdef[[
int memcmp(const void *s1, const void *s2, size_t n);
typedef struct { uint64_t key; uint32_t val; uint8_t state; } u64_entry_t;
typedef struct { const uint8_t *ptr; uint32_t len; uint32_t val; uint8_t state; } str_entry_t;
]]

local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local mul32 = common.mul32
local STR_POOL_N = 262144

local function hash_idx(idx)
  local h = mul32(bxor(idx, rshift(idx, 16)), 0x45d9f3b)
  h = mul32(bxor(h, rshift(h, 16)), 0x45d9f3b)
  return bxor(h, rshift(h, 16))
end

local function hash_bytes(ptr, len)
  local h = bit.tobit(0x811c9dc5)
  for i = 0, len - 1 do
    h = mul32(bxor(h, ptr[i]), 0x01000193)
  end
  return h
end

local function run_churn(ops, seed, pool_ptrs, pool_lens)
  local half = math.floor(ops / 2)
  local st = ffi.new("int32_t[1]")
  st[0] = bit.tobit(seed)
  local acc = bit.tobit(0)

  -- Phase A: flat open-addressed u64 -> u32 table (cap = 1 << 20 = 1,048,576, load <= 50%)
  local ucap = 1048576
  local umask = ucap - 1
  local utab = ffi.new("u64_entry_t[?]", ucap)

  for _ = 1, half do
    local r = common.splitmix32(st)
    local idx = band(r, 0x7FFFF)
    local key = ffi.cast("uint64_t", idx) * 1048576ULL + ffi.cast("uint64_t", bxor(idx, 0x5A5A5))
    local act = band(rshift(bit.tobit(r), 30), 3)
    local pos = band(hash_idx(idx), umask)

    if act < 2 then
      local first_del = -1
      while true do
        local s = utab[pos].state
        if s == 0 then
          local tgt = first_del >= 0 and first_del or pos
          utab[tgt].key = key; utab[tgt].val = r; utab[tgt].state = 1
          break
        elseif s == 1 and utab[pos].key == key then
          utab[pos].val = r
          break
        elseif s == 2 and first_del < 0 then
          first_del = pos
        end
        pos = band(pos + 1, umask)
      end
    elseif act == 2 then
      while true do
        local s = utab[pos].state
        if s == 0 then break end
        if s == 1 and utab[pos].key == key then
          acc = bit.tobit(acc + bit.tobit(utab[pos].val))
          break
        end
        pos = band(pos + 1, umask)
      end
    else
      while true do
        local s = utab[pos].state
        if s == 0 then break end
        if s == 1 and utab[pos].key == key then
          utab[pos].state = 2
          break
        end
        pos = band(pos + 1, umask)
      end
    end
  end
  for i = 0, ucap - 1 do
    if utab[i].state == 1 then acc = bit.tobit(acc + bit.tobit(utab[i].val)) end
  end
  utab = nil

  -- Phase B: flat open-addressed string -> u32 table (cap = 524,288)
  local scap = 524288
  local smask = scap - 1
  local stab = ffi.new("str_entry_t[?]", scap)
  for _ = 1, half do
    local r = common.splitmix32(st)
    local idx = band(r, 0x3FFFF)
    local act = band(rshift(bit.tobit(r), 30), 3)
    local kp = pool_ptrs[idx]
    local kl = pool_lens[idx]
    local pos = band(hash_bytes(kp, kl), smask)

    if act < 2 then
      local first_del = -1
      while true do
        local s = stab[pos].state
        if s == 0 then
          local tgt = first_del >= 0 and first_del or pos
          stab[tgt].ptr = kp; stab[tgt].len = kl; stab[tgt].val = r; stab[tgt].state = 1
          break
        elseif s == 1 and stab[pos].len == kl and ffi.C.memcmp(stab[pos].ptr, kp, kl) == 0 then
          stab[pos].val = r
          break
        elseif s == 2 and first_del < 0 then
          first_del = pos
        end
        pos = band(pos + 1, smask)
      end
    elseif act == 2 then
      while true do
        local s = stab[pos].state
        if s == 0 then break end
        if s == 1 and stab[pos].len == kl and ffi.C.memcmp(stab[pos].ptr, kp, kl) == 0 then
          acc = bit.tobit(acc + bit.tobit(stab[pos].val))
          break
        end
        pos = band(pos + 1, smask)
      end
    else
      while true do
        local s = stab[pos].state
        if s == 0 then break end
        if s == 1 and stab[pos].len == kl and ffi.C.memcmp(stab[pos].ptr, kp, kl) == 0 then
          stab[pos].state = 2
          break
        end
        pos = band(pos + 1, smask)
      end
    end
  end
  for i = 0, scap - 1 do
    if stab[i].state == 1 then acc = bit.tobit(acc + bit.tobit(stab[i].val)) end
  end
  return bit.tohex(acc, 8)
end

local cfg = common.parse_flags({ warmup = 2, iters = 5, ops = 10000000, seed = 42 })
local pbuf = ffi.new("uint8_t[?]", STR_POOL_N * 24)
local pptrs = ffi.new("const uint8_t*[?]", STR_POOL_N)
local plens = ffi.new("uint32_t[?]", STR_POOL_N)
local pst = ffi.new("int32_t[1]")
pst[0] = bxor(bit.tobit(cfg.seed), bit.tobit(0xCAFEBABE))
local off = 0
for i = 0, STR_POOL_N - 1 do
  local r = common.splitmix32(pst)
  local s = string.format("k_%08x_%x", r, band(i, 0xFF))
  local n = #s
  ffi.copy(pbuf + off, s, n)
  pptrs[i] = pbuf + off
  plens[i] = n
  off = off + n + 1
end

local w_ns, i_ns = {}, {}
local chk = ""
for w = 1, cfg.warmup do
  local t0 = common.now_ns()
  chk = run_churn(cfg.ops, cfg.seed, pptrs, plens)
  w_ns[w] = common.now_ns() - t0
end
for it = 1, cfg.iters do
  local t0 = common.now_ns()
  chk = run_churn(cfg.ops, cfg.seed, pptrs, plens)
  i_ns[it] = common.now_ns() - t0
end
common.print_timings(chk, w_ns, i_ns)
