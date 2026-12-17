package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local common = require("common")

ffi.cdef[[
int memcmp(const void *s1, const void *s2, size_t n);
]]

local B_SPACE, B_TAB, B_CR, B_NL = 32, 9, 13, 10
local B_QUOTE, B_BS, B_LBRACE, B_RBRACE = 34, 92, 123, 125
local B_LBRACK, B_RBRACK, B_COLON, B_COMMA = 91, 93, 58, 44
local B_MINUS, B_DOT, B_0, B_9 = 45, 46, 48, 57
local B_t, B_f, B_n, B_e, B_E, B_PLUS = 116, 102, 110, 101, 69, 43

local function skip_ws(buf, p, len)
  while p < len do
    local c = buf[p]
    if c == B_SPACE or c == B_TAB or c == B_CR then p = p + 1 else break end
  end
  return p
end

local function scan_str(buf, p, len)
  p = p + 1 -- skip '"'
  local start = p
  while p < len do
    local c = buf[p]
    if c == B_QUOTE then return start, p - start, p + 1 end
    if c == B_BS then p = p + 2 else p = p + 1 end
  end
  error("unterminated string")
end

local function parse_int(buf, p, len)
  local neg = false
  if p < len and buf[p] == B_MINUS then neg = true; p = p + 1 end
  local v = 0
  while p < len do
    local c = buf[p]
    if c >= B_0 and c <= B_9 then v = v * 10 + (c - B_0); p = p + 1 else break end
  end
  if neg then v = -v end
  return v, p
end

local function parse_score_cents(buf, p, len)
  local neg = false
  if p < len and buf[p] == B_MINUS then neg = true; p = p + 1 end
  local whole = 0
  while p < len do
    local c = buf[p]
    if c >= B_0 and c <= B_9 then whole = whole * 10 + (c - B_0); p = p + 1 else break end
  end
  local frac, fd = 0, 0
  if p < len and buf[p] == B_DOT then
    p = p + 1
    while p < len do
      local c = buf[p]
      if c >= B_0 and c <= B_9 then
        if fd < 2 then frac = frac * 10 + (c - B_0); fd = fd + 1 end
        p = p + 1
      else break end
    end
  end
  while fd < 2 do frac = frac * 10; fd = fd + 1 end
  local res = whole * 100 + frac
  if neg then res = -res end
  return res, p
end

local skip_value
skip_value = function(buf, p, len)
  p = skip_ws(buf, p, len)
  local c = buf[p]
  if c == B_QUOTE then
    local _, _, np = scan_str(buf, p, len)
    return np
  elseif c == B_LBRACE then
    p = skip_ws(buf, p + 1, len)
    if buf[p] == B_RBRACE then return p + 1 end
    while true do
      local _, _, np = scan_str(buf, p, len)
      p = skip_ws(buf, np, len) + 1 -- ':'
      p = skip_value(buf, p, len)
      p = skip_ws(buf, p, len)
      if buf[p] == B_COMMA then p = skip_ws(buf, p + 1, len)
      elseif buf[p] == B_RBRACE then return p + 1
      else error("bad obj") end
    end
  elseif c == B_LBRACK then
    p = skip_ws(buf, p + 1, len)
    if buf[p] == B_RBRACK then return p + 1 end
    while true do
      p = skip_value(buf, p, len)
      p = skip_ws(buf, p, len)
      if buf[p] == B_COMMA then p = skip_ws(buf, p + 1, len)
      elseif buf[p] == B_RBRACK then return p + 1
      else error("bad arr") end
    end
  elseif c == B_t then return p + 4
  elseif c == B_f then return p + 5
  elseif c == B_n then return p + 4
  else
    if buf[p] == B_MINUS then p = p + 1 end
    while p < len and buf[p] >= B_0 and buf[p] <= B_9 do p = p + 1 end
    if p < len and buf[p] == B_DOT then
      p = p + 1
      while p < len and buf[p] >= B_0 and buf[p] <= B_9 do p = p + 1 end
    end
    if p < len and (buf[p] == B_e or buf[p] == B_E) then
      p = p + 1
      if p < len and (buf[p] == B_PLUS or buf[p] == B_MINUS) then p = p + 1 end
      while p < len and buf[p] >= B_0 and buf[p] <= B_9 do p = p + 1 end
    end
    return p
  end
end

local function parse_ndjson(buf, len)
  local p = 0
  local count, sum_cents, sum_lat = 0, 0, 0
  while p < len do
    while p < len do
      local c = buf[p]
      if c == B_NL or c == B_CR or c == B_SPACE or c == B_TAB then p = p + 1 else break end
    end
    if p >= len then break end
    p = skip_ws(buf, p + 1, len) -- '{'

    local active, region_ok = false, false
    local score_cents, latency_ms, retries = 0, 0, 999

    while p < len and buf[p] ~= B_RBRACE do
      local ks, kl, np = scan_str(buf, p, len)
      p = skip_ws(buf, np, len) + 1 -- ':'
      p = skip_ws(buf, p, len)
      if kl == 6 and ffi.C.memcmp(buf + ks, "active", 6) == 0 then
        if buf[p] == B_t then active = true; p = p + 4 else active = false; p = p + 5 end
      elseif kl == 6 and ffi.C.memcmp(buf + ks, "region", 6) == 0 then
        local vs, vl, np2 = scan_str(buf, p, len)
        p = np2
        region_ok = (vl == 10 and ffi.C.memcmp(buf + vs, "eu-central", 10) == 0)
      elseif kl == 5 and ffi.C.memcmp(buf + ks, "score", 5) == 0 then
        score_cents, p = parse_score_cents(buf, p, len)
      elseif kl == 4 and ffi.C.memcmp(buf + ks, "meta", 4) == 0 then
        p = skip_ws(buf, p + 1, len) -- '{'
        while p < len and buf[p] ~= B_RBRACE do
          local mks, mkl, mnp = scan_str(buf, p, len)
          p = skip_ws(buf, mnp, len) + 1
          p = skip_ws(buf, p, len)
          if mkl == 10 and ffi.C.memcmp(buf + mks, "latency_ms", 10) == 0 then
            latency_ms, p = parse_int(buf, p, len)
          elseif mkl == 7 and ffi.C.memcmp(buf + mks, "retries", 7) == 0 then
            retries, p = parse_int(buf, p, len)
          else
            p = skip_value(buf, p, len)
          end
          p = skip_ws(buf, p, len)
          if buf[p] == B_COMMA then p = skip_ws(buf, p + 1, len) end
        end
        p = p + 1 -- '}'
      else
        p = skip_value(buf, p, len)
      end
      p = skip_ws(buf, p, len)
      if buf[p] == B_COMMA then p = skip_ws(buf, p + 1, len) end
    end
    p = p + 1 -- '}'

    if active and region_ok and retries <= 2 then
      count = count + 1
      sum_cents = sum_cents + score_cents
      sum_lat = sum_lat + latency_ms
    end
  end
  return string.format("%.0f:%.0f:%.0f", count, sum_cents, sum_lat)
end

local cfg = common.parse_flags({ warmup = 2, iters = 5, file = "data/events_100mb.ndjson" })
local f = assert(io.open(cfg.file, "rb"))
local data = f:read("*a")
f:close()
local buf = ffi.cast("const uint8_t*", data)
local len = #data

local w_ns, i_ns = {}, {}
local chk = ""
for w = 1, cfg.warmup do
  local t0 = common.now_ns()
  chk = parse_ndjson(buf, len)
  w_ns[w] = common.now_ns() - t0
end
for it = 1, cfg.iters do
  local t0 = common.now_ns()
  chk = parse_ndjson(buf, len)
  i_ns[it] = common.now_ns() - t0
end
common.print_timings(chk, w_ns, i_ns)
