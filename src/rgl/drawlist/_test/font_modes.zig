//! Tests: a sample to look at, `.zig-cache/tmp/font-modes.png`: lines of
//! Segoe UI and Consolas at 9, 11 and 14 points in each combination of the
//! raster flags (issue N260), light text on the reference's background.

const std = @import("std");
const draw = @import("../__root__.zig");
const rgl = @import("../../__root__.zig");
const font = rgl.font.cache;
const fonts = @import("../../font/cache/_test/fonts.zig");

const testing = std.testing;
const RGBAf32 = rgl.color.RGBAf32;

/// The RAD Debugger's default theme (`src/raddbg/raddbg.mdesk`): `text`
/// 0xe5e5e5 on `background` 0x1f1f1f.
const text: RGBAf32 = .{ .r = 229.0 / 255.0, .g = 229.0 / 255.0, .b = 229.0 / 255.0, .a = 1 };
const background: rgl.color.RGBA = .{ .r = 0x1f, .g = 0x1f, .b = 0x1f, .a = 255 };

const modes = [_]struct { flags: font.RasterFlags, name: []const u8 }{
    .{ .flags = .{}, .name = "sharp" },
    .{ .flags = .{ .hinted = true }, .name = "sharp hinted" },
    .{ .flags = .{ .smooth = true }, .name = "smooth" },
    .{ .flags = .{ .smooth = true, .hinted = true }, .name = "smooth hinted" },
};

test "drawlist: a sample of every raster mode, written to look at" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const sans = try fonts.open(&cache, fonts.segoe);
    const mono = try fonts.open(&cache, fonts.consolas);

    var b: draw.Bucket = .empty;
    var y: f32 = 6;
    for ([_]font.Tag{ sans, mono }) |tag| for ([_]f32{ 9, 11, 14 }) |size| {
        const sample = if (tag == sans) "The quick brown fox jumps over the lazy dog 0123456789" else "fn main() !void { x[i] = 0x7f; } // the lazy dog";
        for (modes) |m| {
            const metrics = cache.metrics(tag, size);
            y += @ceil(metrics.ascent);
            const line = try arena.print("{s} {d}: {s}", .{ m.name, size, sample });
            try b.text(arena, &cache, tag, size, 0, 4 * try cache.columnSize(tag, size, .{}), m.flags, .{ .x = 6, .y = y }, text, line);
            y += @ceil(metrics.descent + metrics.line_gap);
        }
        y += 6;
    };
    var surface = try rgl.Surface.init(arena, 720, @intFromFloat(y), .{ .sw = .{ .fill = background } });
    try draw.submit(testing.allocator, &surface, &b);

    const png = try rgl.codecs.png.encode(arena, &surface.impl.sw.target);
    const dir = std.Io.Dir.cwd();
    try dir.createDirPath(testing.io, ".zig-cache/tmp");
    try dir.writeFile(testing.io, .{ .sub_path = ".zig-cache/tmp/font-modes.png", .data = png });
}
