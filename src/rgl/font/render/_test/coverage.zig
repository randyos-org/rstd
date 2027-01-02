//! Tests: the antialiasing modes and the coverage shading (issue N260); the
//! defaults leave every bitmap as it was.

const std = @import("std");
const rstd = @import("rstd");
const rasterize = rstd.rgl.font.render.rasterize;
const coverage = rstd.rgl.font.render.coverage;
const hint = rstd.rgl.font.hint;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const Vertex = rstd.rgl.font.sfnt.aux_types.Vertex;
const Coverage = @import("../../../image.zig").Image(u8);

const testing = std.testing;

const segoe = "C:\\Windows\\Fonts\\segoeui.ttf";

fn readFont(al: std.mem.Allocator) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, segoe, al, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
}

fn hash(width: u16, height: u16, pixels: []const u8) u64 {
    var h: std.hash.Wyhash = .init(0);
    h.update(std.mem.asBytes(&width));
    h.update(std.mem.asBytes(&height));
    h.update(pixels);
    return h.final();
}

/// Segoe UI's `a`, `g` and `W` at 14.67 pixels, unhinted, and hinted at 15,
/// as the rasterizer drew them before N260 (commit 3c75afb1).
const pinned = [_][2]u64{
    .{ 0xd9a8f2b08a8f7ee1, 0x27c080eb5d41e696 },
    .{ 0x98aa63bbf55ba795, 0xdd3305ad6ca0057 },
    .{ 0x3e6d24bfc1c5b4bd, 0x4af86d3157da4dd },
};

test "coverage: the default options draw glyphs as before, byte for byte" {
    const al = testing.allocator;
    const bytes = try readFont(al);
    defer al.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(al);
    defer arena.deinit();
    const sfnt = try Sfnt.init(arena.allocator(), bytes, .{});
    var font: hint.Font = .init(al, &sfnt);
    defer font.deinit();
    const scale = 14.666667 / @as(f32, @floatFromInt(sfnt.head.?.unitsPerEm()));
    for ("agW", pinned) |c, want| {
        const gid = sfnt.getGlyphIndex(c) orelse return error.TestUnexpectedResult;
        var px: std.ArrayList(u8) = .empty;
        defer px.deinit(al);
        for ([_]coverage.Options{ .{}, .{ .gamma = 1, .contrast = 0 } }) |cov| {
            px.clearRetainingCapacity();
            const u = try rasterize.glyphBitmapWith(sfnt, al, &px, gid, scale, scale, cov);
            try testing.expectEqual(want[0], hash(u.width, u.height, px.items));
            px.clearRetainingCapacity();
            const h = try rasterize.glyphBitmapHintedSize(&font, al, &px, @backingInt(gid), 15 << 6, .{}, cov);
            try testing.expectEqual(want[1], hash(h.bitmap.width, h.bitmap.height, px.items));
        }
        px.clearRetainingCapacity();
        const u = try rasterize.glyphBitmap(sfnt, al, &px, gid, scale, scale);
        try testing.expectEqual(want[0], hash(u.width, u.height, px.items));
    }
}

fn byte(o: coverage.Options, v: u8) u8 {
    var p = [1]u8{v};
    coverage.apply(&p, o);
    return p[0];
}

test "coverage: gamma 1 and contrast 0 leave coverage as it is" {
    for (0..256) |i| {
        const v: u8 = @intCast(i);
        const a = @as(f32, @floatFromInt(i)) / 255;
        try testing.expectApproxEqAbs(a, (coverage.Options{}).shade(a), 1e-6);
        // each alone: the gamma's part with contrast 0, the contrast's with gamma 1
        try testing.expectApproxEqAbs(std.math.pow(f32, a, 1.0 / 1.5), (coverage.Options{ .gamma = 1.5 }).shade(a), 1e-6);
        try testing.expectApproxEqAbs(a * 2 / (a + 1), (coverage.Options{ .contrast = 1 }).shade(a), 1e-6);
        try testing.expectEqual(v, byte(.{}, v));
    }
}

test "coverage: gamma 1.5 gives DirectWrite's values for white on black, contrast its curve" {
    // measured from DirectWrite's bitmap render target (issue N260)
    const measured = [_][2]u8{ .{ 5, 19 }, .{ 32, 64 }, .{ 80, 118 }, .{ 128, 161 }, .{ 208, 223 }, .{ 240, 245 } };
    for (measured) |m| try testing.expectEqual(m[1], byte(.{ .gamma = 1.5 }, m[0]));
    try testing.expectEqual(@as(u8, 0), byte(.{ .gamma = 1.5, .contrast = 1 }, 0));
    try testing.expectEqual(@as(u8, 255), byte(.{ .gamma = 1.5, .contrast = 1 }, 255));
    // `DWrite_EnhanceContrast` at k = 1: a half becomes two thirds
    try testing.expectEqual(@as(u8, 170), byte(.{ .contrast = 1 }, 128));
}

/// A box from (1.25, 2.25) to (6.75, 5.75), drawn per `mode` into 8 by 8.
fn box(mode: coverage.Antialias, out: *[64]u8) !void {
    const v = [_][2]f32{ .{ 1.25, 2.25 }, .{ 6.75, 2.25 }, .{ 6.75, 5.75 }, .{ 1.25, 5.75 } };
    var outline: [5]Vertex = undefined;
    outline[0].set(.vmove, @intFromFloat(v[0][0] * 64), @intFromFloat(v[0][1] * 64), 0, 0);
    for (1..4) |i| outline[i].set(.vline, @intFromFloat(v[i][0] * 64), @intFromFloat(v[i][1] * 64), 0, 0);
    outline[4] = outline[0];
    outline[4].type = .vline;
    @memset(out, 0xaa);
    const bitmap: Coverage = .{ .width = 8, .height = 8, .data = out };
    try rasterize.rasterize(testing.allocator, bitmap, &outline, .{ .flatness_in_pixels = 0.35, .scale_x = 1.0 / 64.0, .scale_y = 1.0 / 64.0, .shift_x = 0, .shift_y = 0, .off_x = 0, .off_y = -8, .invert = true, .coverage = .{ .antialias = mode } });
}

test "coverage: horizontal antialiasing samples each row's center, aliased each pixel's" {
    var px: [64]u8 = undefined;
    // 2.25 to 5.75 up is rows 2 to 5 down, the first and last three quarters
    try box(.grayscale, &px);
    try testing.expectEqual(@as(u8, 191), px[2 * 8 + 3]);
    try testing.expectEqual(@as(u8, 255), px[3 * 8 + 3]);
    try box(.horizontal, &px);
    for (0..8) |y| {
        const inside = y >= 2 and y <= 5;
        // whole pixels across are full, the edges partial
        try testing.expectEqual(@as(u8, if (inside) 255 else 0), px[y * 8 + 3]);
        try testing.expectEqual(@as(u8, if (inside) 191 else 0), px[y * 8 + 1]);
        try testing.expectEqual(@as(u8, if (inside) 191 else 0), px[y * 8 + 6]);
    }
    try box(.aliased, &px);
    for (0..8) |y| for (0..8) |x| {
        const inside = y >= 2 and y <= 5 and x >= 1 and x <= 6;
        try testing.expectEqual(@as(u8, if (inside) 255 else 0), px[y * 8 + x]);
    };
}

test "coverage: an aliased glyph has only 0 and 255" {
    const al = testing.allocator;
    const bytes = try readFont(al);
    defer al.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(al);
    defer arena.deinit();
    const sfnt = try Sfnt.init(arena.allocator(), bytes, .{});
    var font: hint.Font = .init(al, &sfnt);
    defer font.deinit();
    const scale = 14.666667 / @as(f32, @floatFromInt(sfnt.head.?.unitsPerEm()));
    var px: std.ArrayList(u8) = .empty;
    defer px.deinit(al);
    for ("ag@W") |c| {
        const gid = sfnt.getGlyphIndex(c) orelse return error.TestUnexpectedResult;
        _ = try rasterize.glyphBitmapWith(sfnt, al, &px, gid, scale, scale, .{ .antialias = .aliased, .gamma = 1.5 });
        _ = try rasterize.glyphBitmapHintedSize(&font, al, &px, @backingInt(gid), 939, .{}, .{ .antialias = .aliased });
    }
    var on: usize = 0;
    for (px.items) |p| {
        try testing.expect(p == 0 or p == 255);
        on += @intFromBool(p == 255);
    }
    try testing.expect(on > 0 and on < px.items.len);
}
