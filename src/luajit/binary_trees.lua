package.path = arg[0]:match("(.*/)") .. "?.lua;" .. package.path
local ffi = require("ffi")
local common = require("common")

ffi.cdef[[
typedef struct { int32_t left; int32_t right; } bt_node_t;
]]

local arena_pos = 0

local function make_tree(buf, depth)
  local idx = arena_pos
  arena_pos = idx + 1
  if depth > 0 then
    buf[idx].left = make_tree(buf, depth - 1)
    buf[idx].right = make_tree(buf, depth - 1)
  else
    buf[idx].left = -1
    buf[idx].right = -1
  end
  return idx
end

local function check_tree(buf, idx)
  local l = buf[idx].left
  if l < 0 then return 1 end
  return 1 + check_tree(buf, l) + check_tree(buf, buf[idx].right)
end

local function run_binary_trees(max_depth)
  local min_depth = 4
  if max_depth < min_depth + 2 then max_depth = min_depth + 2 end
  local stretch_depth = max_depth + 1

  local stretch_buf = ffi.new("bt_node_t[?]", bit.lshift(1, stretch_depth + 1))
  arena_pos = 0
  local total = check_tree(stretch_buf, make_tree(stretch_buf, stretch_depth))
  stretch_buf = nil

  local max_nodes = bit.lshift(1, max_depth + 1)
  local long_buf = ffi.new("bt_node_t[?]", max_nodes)
  arena_pos = 0
  local long_root = make_tree(long_buf, max_depth)

  local scratch = ffi.new("bt_node_t[?]", max_nodes)
  for depth = min_depth, max_depth, 2 do
    local iterations = bit.lshift(1, max_depth - depth + min_depth)
    local sum = 0
    for _ = 1, iterations do
      arena_pos = 0
      sum = sum + check_tree(scratch, make_tree(scratch, depth))
    end
    total = total + sum
  end
  total = total + check_tree(long_buf, long_root)
  return total
end

local cfg = common.parse_flags({ warmup = 2, iters = 5, depth = 21 })
local w_ns, i_ns = {}, {}
local total = 0
for w = 1, cfg.warmup do
  local t0 = common.now_ns()
  total = run_binary_trees(cfg.depth)
  w_ns[w] = common.now_ns() - t0
end
for it = 1, cfg.iters do
  local t0 = common.now_ns()
  total = run_binary_trees(cfg.depth)
  i_ns[it] = common.now_ns() - t0
end
common.print_timings(string.format("%.0f", total), w_ns, i_ns)
