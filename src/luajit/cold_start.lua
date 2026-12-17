local bit = require("bit")
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift

local seed = tonumber(arg[1]) or 42
local h = bit.tobit(0x811c9dc5)
-- 0x01000193 = 16777619; exact 32-bit mul via 16-bit split (0x0100 * 65536 + 0x0193)
local s31 = (seed * 31) % 4294967296
for i = 0, 9999 do
  local b = band(bxor(bit.tobit(s31 + i * 17), rshift(i, 3)), 0xFF)
  h = bxor(h, b)
  local lo = band(h, 0xFFFF)
  local hi = rshift(h, 16)
  h = bit.tobit(lo * 0x0193 + ((hi * 0x0193 + lo * 0x0100) % 65536) * 65536)
end
io.write("CHECKSUM=", bit.tohex(h, 8), "\n")
