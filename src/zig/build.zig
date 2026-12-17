const std = @import("std");

pub fn build(b: *std.Build) void {
    const opt_str = b.option([]const u8, "optimize", "Optimization mode (ReleaseFast/fast/safe/small/debug)");
    const optimize: std.builtin.Optimize = if (opt_str) |s|
        std.builtin.Optimize.fromString(s) orelse blk: {
            if (std.mem.eql(u8, s, "fast")) break :blk .fast;
            if (std.mem.eql(u8, s, "safe")) break :blk .safe;
            if (std.mem.eql(u8, s, "small")) break :blk .small;
            if (std.mem.eql(u8, s, "debug")) break :blk .debug;
            break :blk .fast;
        }
    else
        .fast;

    const target = b.standardTargetOptions(.{
        .default_target = .{
            .cpu_model = .native,
        },
    });

    const BinSpec = struct {
        name: []const u8,
        src: []const u8,
        single_threaded: bool,
    };

    const bins = [_]BinSpec{
        .{ .name = "cold_start", .src = "src/cold_start.zig", .single_threaded = true },
        .{ .name = "nbody", .src = "src/nbody.zig", .single_threaded = true },
        .{ .name = "sieve", .src = "src/sieve.zig", .single_threaded = true },
        .{ .name = "matmul", .src = "src/matmul.zig", .single_threaded = false },
        .{ .name = "binary_trees", .src = "src/binary_trees.zig", .single_threaded = true },
        .{ .name = "json_parse", .src = "src/json_parse.zig", .single_threaded = true },
        .{ .name = "hashmap_churn", .src = "src/hashmap_churn.zig", .single_threaded = true },
        .{ .name = "mandelbrot_mt", .src = "src/mandelbrot_mt.zig", .single_threaded = false },
        .{ .name = "http_echo", .src = "src/http_echo.zig", .single_threaded = false },
    };

    for (bins) |spec| {
        const mod = b.createModule(.{
            .root_source_file = b.path(spec.src),
            .target = target,
            .optimize = optimize,
            .single_threaded = spec.single_threaded,
            .strip = true,
            .omit_frame_pointer = true,
        });
        const exe = b.addExecutable(.{
            .name = spec.name,
            .root_module = mod,
        });
        exe.lto = .full;
        b.installArtifact(exe);
    }
}
