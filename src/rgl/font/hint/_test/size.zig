//! Tests: hinting at a size between whole pixels (issue N259), with Segoe
//! UI from the Windows fonts folder; skipped where it is missing.

const std = @import("std");
const rstd = @import("rstd");
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const Font = rstd.rgl.font.hint.Font;
const hinted = rstd.rgl.font.render.hinted;

const testing = std.testing;

const segoe = "C:\\Windows\\Fonts\\segoeui.ttf";

/// 11 points at 96 DPI, 14.67 pixels, in 26.6.
const size_11pt: u32 = 939;

fn readFont(al: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, al, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
}

fn gidOf(sfnt: *const Sfnt, c: u21) !u16 {
    return @backingInt(sfnt.getGlyphIndex(c) orelse return error.TestUnexpectedResult);
}

test "hinting at a fractional size: whole sizes as before, TrueType at the whole ppem its head flags ask" {
    const al = testing.allocator;
    const bytes = try readFont(al, segoe);
    defer al.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(al);
    defer arena.deinit();
    const sfnt = try Sfnt.init(arena.allocator(), bytes, .{});
    try testing.expect(sfnt.head.?.flags() & 8 != 0);
    var font: Font = .init(al, &sfnt);
    defer font.deinit();
    const gid = try gidOf(&sfnt, 'g');
    // a whole size in 26.6 is the whole ppem
    for ([_]Font.Mode{ .none, .designer, .auto }) |mode| {
        var a = try font.load(al, gid, 15, .{ .mode = mode });
        defer a.deinit(al);
        var b = try font.loadSize(al, gid, 15 << 6, .{ .mode = mode });
        defer b.deinit(al);
        try testing.expectEqualSlices([2]i32, a.points, b.points);
        try testing.expectEqual(a.advance, b.advance);
        try testing.expectEqual(@as(u32, 15 << 6), b.em);
    }
    // the bytecode hints at 15 pixels; unhinted and autohinted loads take 14.67
    var whole = try font.load(al, gid, 15, .{ .mode = .designer });
    defer whole.deinit(al);
    var frac = try font.loadSize(al, gid, size_11pt, .{ .mode = .designer });
    defer frac.deinit(al);
    try testing.expectEqual(@as(u32, 15 << 6), frac.em);
    try testing.expectEqualSlices([2]i32, whole.points, frac.points);
    var plain = try font.loadSize(al, gid, size_11pt, .{ .mode = .none });
    defer plain.deinit(al);
    try testing.expectEqual(size_11pt, plain.em);
    const design: f64 = @floatFromInt(sfnt.getGlyphMetrics(@fromBackingInt(gid)).advance_width);
    const want = design * size_11pt / @as(f64, @floatFromInt(sfnt.head.?.unitsPerEm()));
    try testing.expectApproxEqAbs(want, @as(f64, @floatFromInt(plain.advance)), 1);
    var auto = try font.loadSize(al, gid, size_11pt, .{ .mode = .auto });
    defer auto.deinit(al);
    try testing.expectEqual(size_11pt, auto.em);
}

test "hinting at a fractional size: without head flags bit 3 the bytecode hints at the size itself" {
    const al = testing.allocator;
    const bytes = try readFont(al, segoe);
    defer al.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(al);
    defer arena.deinit();
    var probe = try Sfnt.init(arena.allocator(), bytes, .{});
    const at = @intFromPtr(probe.head.?.table_data.ptr) - @intFromPtr(bytes.ptr);
    bytes[at + 17] &= ~@as(u8, 8);
    probe = try Sfnt.init(arena.allocator(), bytes, .{});
    try testing.expect(probe.head.?.flags() & 8 == 0);
    var font: Font = .init(al, &probe);
    defer font.deinit();
    const gid = try gidOf(&probe, 'g');
    var whole = try font.load(al, gid, 15, .{ .mode = .designer });
    defer whole.deinit(al);
    var frac = try font.loadSize(al, gid, size_11pt, .{ .mode = .designer });
    defer frac.deinit(al);
    try testing.expectEqual(size_11pt, frac.em);
    try testing.expect(!std.mem.eql([2]i32, whole.points, frac.points));
    // still grid-fitted: whole pixels of advance
    try testing.expectEqual(@as(i32, 0), @mod(frac.advance, 64));
}

test "hinted bitmaps: a glyph past 512 pixels is drawn, not refused" {
    const al = testing.allocator;
    const bytes = try readFont(al, segoe);
    defer al.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(al);
    defer arena.deinit();
    const sfnt = try Sfnt.init(arena.allocator(), bytes, .{});
    var font: Font = .init(al, &sfnt);
    defer font.deinit();
    var px: std.ArrayList(u8) = .empty;
    defer px.deinit(al);
    const r = try hinted.glyphBitmapHinted(&font, al, &px, try gidOf(&sfnt, 'H'), 1200, .{ .mode = .designer });
    try testing.expect(r.bitmap.height > 512);
    // the left stem is solid halfway up
    const w: usize = r.bitmap.width;
    const row = px.items[(r.bitmap.height / 2) * w ..][0..w];
    try testing.expectEqual(@as(u8, 255), row[w / 20]);
}
