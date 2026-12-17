const std = @import("std");

/// Unchained cold-start: zero-allocation static binary + hand-written x86_64 inline ASM
/// FNV-1a kernel + direct Linux write/exit_group syscalls.
inline fn fnv1aAsm(seed: u32) u32 {
    var h: u32 = 0x811c9dc5;
    var s31: u32 = seed *% 31;
    var i: u32 = 0;
    asm volatile (
        \\.p2align 4
        \\1:
        \\movl %[i], %%ecx
        \\shrl $3, %%ecx
        \\xorl %[s31], %%ecx
        \\movzbl %%cl, %%ecx
        \\xorl %%ecx, %[h]
        \\imull $0x01000193, %[h], %[h]
        \\addl $17, %[s31]
        \\addl $1, %[i]
        \\cmpl $10000, %[i]
        \\jne 1b
        : [h] "+r" (h),
          [s31] "+r" (s31),
          [i] "+r" (i),
        :
        : .{ .rcx = true, .cc = true }
    );
    return h;
}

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

    const h = fnv1aAsm(seed);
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

    // Direct Linux SYS_write (1) + SYS_exit_group (231) in inline ASM
    asm volatile (
        \\syscall
        :
        : [nr] "{rax}" (@as(usize, 1)),
          [fd] "{rdi}" (@as(usize, 1)),
          [buf] "{rsi}" (@intFromPtr(&out)),
          [len] "{rdx}" (@as(usize, 18)),
        : .{ .rcx = true, .r11 = true, .memory = true }
    );
    asm volatile (
        \\syscall
        :
        : [nr] "{rax}" (@as(usize, 231)),
          [code] "{rdi}" (@as(usize, 0)),
        : .{ .rcx = true, .r11 = true }
    );
    unreachable;
}
