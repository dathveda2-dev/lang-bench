package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local bit = require("bit")
local common = require("common")

local band, bor, bnot, lshift, rshift = bit.band, bit.bor, bit.bnot, bit.lshift, bit.rshift
local SEG_BYTES = 32768
local SEG_BITS = SEG_BYTES * 8
local PAT_PERIOD = 3 * 5 * 7 * 11 * 13

local pop8 = ffi.new("uint8_t[256]")
for i = 0, 255 do
  local x, c = i, 0
  while x > 0 do x = band(x, x - 1); c = c + 1 end
  pop8[i] = c
end

local function run_sieve(limit)
  if limit < 2 then return 0, 0 end
  if limit == 2 then return 1, 2 end

  local sq = math.floor(math.sqrt(limit)) + 1
  local small = ffi.new("uint8_t[?]", sq + 2)
  local primes = ffi.new("uint32_t[?]", math.floor(sq / 2) + 16)
  local next_idx = ffi.new("double[?]", math.floor(sq / 2) + 16)
  local nprimes = 0

  for i = 3, sq, 2 do
    if small[i] == 0 then
      if i > 13 then
        primes[nprimes] = i
        next_idx[nprimes] = (i * i - 3) * 0.5
        nprimes = nprimes + 1
      end
      local j = i * i
      while j <= sq do small[j] = 1; j = j + i * 2 end
    end
  end

  local pat = ffi.new("uint8_t[?]", PAT_PERIOD + SEG_BYTES + 64)
  local pre = { 3, 5, 7, 11, 13 }
  local pat_bits = PAT_PERIOD * 8
  for k = 1, 5 do
    local p = pre[k]
    local idx = (p - 3) / 2
    while idx < pat_bits do
      pat[rshift(idx, 3)] = bor(pat[rshift(idx, 3)], lshift(1, band(idx, 7)))
      idx = idx + p
    end
  end
  local off = PAT_PERIOD
  while off < PAT_PERIOD + SEG_BYTES do
    local chunk = math.min(PAT_PERIOD, PAT_PERIOD + SEG_BYTES - off)
    ffi.copy(pat + off, pat, chunk)
    off = off + PAT_PERIOD
  end

  local seg = ffi.new("uint8_t[?]", SEG_BYTES)
  local total_bits = math.floor((limit - 3) / 2) + 1
  local count, largest = 1, 2
  for k = 1, 5 do
    if pre[k] <= limit then count = count + 1; largest = pre[k] end
  end

  local low = 0
  while low < total_bits do
    local high = math.min(low + SEG_BITS, total_bits)
    local seg_bits = high - low
    local seg_bytes = math.floor((seg_bits + 7) / 8)

    local pat_off = math.floor(low / 8) % PAT_PERIOD
    ffi.copy(seg, pat + pat_off, seg_bytes)

    for k = 0, nprimes - 1 do
      local j = next_idx[k]
      if j < high then
        local p = primes[k]
        local loc = j - low
        while loc + p * 3 < seg_bits do
          seg[rshift(loc, 3)] = bor(seg[rshift(loc, 3)], lshift(1, band(loc, 7))); loc = loc + p
          seg[rshift(loc, 3)] = bor(seg[rshift(loc, 3)], lshift(1, band(loc, 7))); loc = loc + p
          seg[rshift(loc, 3)] = bor(seg[rshift(loc, 3)], lshift(1, band(loc, 7))); loc = loc + p
          seg[rshift(loc, 3)] = bor(seg[rshift(loc, 3)], lshift(1, band(loc, 7))); loc = loc + p
        end
        while loc < seg_bits do
          seg[rshift(loc, 3)] = bor(seg[rshift(loc, 3)], lshift(1, band(loc, 7)))
          loc = loc + p
        end
        next_idx[k] = low + loc
      end
    end

    local rem = band(seg_bits, 7)
    if rem ~= 0 then
      seg[seg_bytes - 1] = bor(seg[seg_bytes - 1], band(bnot(lshift(1, rem) - 1), 0xFF))
    end

    local seg_primes = 0
    for b = 0, seg_bytes - 1 do
      seg_primes = seg_primes + pop8[band(bnot(seg[b]), 0xFF)]
    end
    count = count + seg_primes

    if seg_primes > 0 then
      for b = seg_bytes - 1, 0, -1 do
        local inv = band(bnot(seg[b]), 0xFF)
        if inv ~= 0 then
          local hi_bit = 7
          while band(inv, lshift(1, hi_bit)) == 0 do hi_bit = hi_bit - 1 end
          local cand = 2 * (low + b * 8 + hi_bit) + 3
          if cand <= limit and cand > largest then largest = cand end
          break
        end
      end
    end
    low = low + SEG_BITS
  end
  return count, largest
end

local cfg = common.parse_flags({ warmup = 2, iters = 7, limit = 1000000000 })
local w_ns, i_ns = {}, {}
local cnt, lrg = 0, 0
for w = 1, cfg.warmup do
  local t0 = common.now_ns()
  cnt, lrg = run_sieve(cfg.limit)
  w_ns[w] = common.now_ns() - t0
end
for it = 1, cfg.iters do
  local t0 = common.now_ns()
  cnt, lrg = run_sieve(cfg.limit)
  i_ns[it] = common.now_ns() - t0
end
common.print_timings(string.format("%.0f:%.0f", cnt, lrg), w_ns, i_ns)
