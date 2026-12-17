const std = @import("std");
const linux = std.os.linux;

pub fn main(init: std.process.Init.Minimal) void {
    var seed: u32 = 42;
    const args = init.args.vector;
    if (args.len > 1) {
        const s = std.mem.sliceTo(args[1], 0);
        var v: u32 = 0;
        for (s) |c| {
            if (c < '0' or c > '9') break;
            v = v *% 10 +% @as(u32, c - '0');
        }
        seed = v;
    }

    var h: u32 = 0x811c9dc5;
    var i: u32 = 0;
    while (i < 10000) : (i += 1) {
        const b: u8 = @truncate(((seed *% 31 +% i *% 17) ^ (i >> 3)) & 0xFF);
        h ^= b;
        h *%= 0x01000193;
    }

    const hex = "0123456789abcdef";
    var out: [18]u8 = undefined;
    @memcpy(out[0..9], "CHECKSUM=");
    out[9] = hex[(h >> 28) & 0xF];
    out[10] = hex[(h >> 24) & 0xF];
    out[11] = hex[(h >> 20) & 0xF];
    out[12] = hex[(h >> 16) & 0xF];
    out[13] = hex[(h >> 12) & 0xF];
    out[14] = hex[(h >> 8) & 0xF];
    out[15] = hex[(h >> 4) & 0xF];
    out[16] = hex[h & 0xF];
    out[17] = '\n';

    _ = linux.write(linux.STDOUT_FILENO, &out, out.len);
}
