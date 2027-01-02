//! Tests: outlines from a font's glyphs, transforms, boxes and TrueType contours.

const std = @import("std");
const rstd = @import("rstd");
const outline = rstd.rgl.font.outline;
const write = rstd.rgl.font.sfnt.write;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;

const testing = std.testing;
const gpa = testing.allocator;
const V2 = outline.V2;

const drop = [_]write.Point{ .{ .x = 500, .y = -100 }, .{ .x = 950, .y = -100, .on_curve = false }, .{ .x = 500, .y = 700 }, .{ .x = 50, .y = -100, .on_curve = false } };
// two off-curve points in a row, with the on-curve point they imply between them
const round_corner = [_]write.Point{ .{ .x = 0, .y = 0 }, .{ .x = 600, .y = 0 }, .{ .x = 800, .y = 0, .on_curve = false }, .{ .x = 1000, .y = 200, .on_curve = false }, .{ .x = 1000, .y = 600 }, .{ .x = 0, .y = 600 } };
const contours = [_][]const write.Point{ &drop, &round_corner };

test "outline: a TrueType glyph read back is the glyph written" {
    const glyphs = [_]write.Glyph{ .{ .name = ".notdef", .advance = 1000 }, .{ .name = "g", .advance = 1000, .contours = &contours, .codepoints = &.{'g'} } };
    const data = try write.write(gpa, .{
        .names = .{ .family = "T", .unique = "T", .full = "T", .version = "Version 1.0", .postscript = "T" },
        .ascent = 800,
        .descent = -200,
        .glyphs = &glyphs,
    });
    defer gpa.free(data);
    const sfnt = try Sfnt.init(gpa, data, .{ .check = true });
    const vs = try sfnt.glyphShape(gpa, @fromBackingInt(1));
    defer gpa.free(vs);
    var o = try outline.fromVertices(gpa, vs, 0.3);
    defer o.deinit(gpa);
    const back = try outline.toTrueType(gpa, o);
    defer outline.freeTrueType(gpa, back);
    try testing.expectEqual(@as(usize, 2), back.len);
    for (contours, back) |want, got| try testing.expectEqualSlices(write.Point, want, got);
}

test "outline: the box of the curves, not of their controls" {
    var b: outline.Builder = .init(gpa, 0.3);
    defer b.deinit();
    try b.moveTo(.{ 0, 0 });
    try b.quadTo(.{ 50, 100 }, .{ 100, 0 });
    var o = try b.finish();
    defer o.deinit(gpa);
    const box = outline.box(o) orelse return error.TestExpectedBox;
    try testing.expectEqual(V2{ 0, 0 }, box.min);
    try testing.expectApproxEqAbs(@as(f64, 100), box.max[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 50), box.max[1], 1e-9);
}

test "outline: the box of contours with implied points and none on the curve" {
    // four off-curve points: four arcs between the implied midpoints, which reach 75
    var pts = [_]outline.Point{ .{ .p = .{ 0, 100 }, .on_curve = false }, .{ .p = .{ 100, 0 }, .on_curve = false }, .{ .p = .{ 0, -100 }, .on_curve = false }, .{ .p = .{ -100, 0 }, .on_curve = false } };
    var cs = [_][]outline.Point{&pts};
    const box = outline.box(.{ .contours = &cs }) orelse return error.TestExpectedBox;
    try testing.expectApproxEqAbs(@as(f64, -75), box.min[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 75), box.max[1], 1e-9);
    var it = outline.segments(&pts);
    var n: usize = 0;
    while (it.next()) |s| : (n += 1) try testing.expect(s.control != null);
    try testing.expectEqual(@as(usize, 4), n);
}

test "outline: transforms" {
    const m = outline.Affine.translate(10, 20).after(outline.Affine.scale(2, -1));
    try testing.expectEqual(V2{ 12, 19 }, m.apply(.{ 1, 1 }));
    try testing.expect(m.flips());
    const r = outline.Affine.rotate(90);
    const p = r.apply(.{ 1, 0 });
    try testing.expectApproxEqAbs(@as(f64, 0), p[0], 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 1), p[1], 1e-12);
    var pts = [_]outline.Point{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 1, 0 } }, .{ .p = .{ 1, 1 } } };
    var cs = [_][]outline.Point{&pts};
    outline.apply(.{ .contours = &cs }, m);
    try testing.expectEqual(V2{ 12, 19 }, pts[2].p);
}

test "outline: lines are simplified and coordinates rounded" {
    var b: outline.Builder = .init(gpa, 0.3);
    defer b.deinit();
    try b.moveTo(.{ 0.2, 0 });
    try b.lineTo(.{ 1000, 0 });
    try b.lineTo(.{ 1000, 500.1 }); // on the line to the next: dropped
    try b.lineTo(.{ 1000, 1000.4 });
    try b.lineTo(.{ 0, 1000 });
    try b.lineTo(.{ 0.2, 0 }); // the start again: dropped
    var o = try b.finish();
    defer o.deinit(gpa);
    const tt = try outline.toTrueType(gpa, o);
    defer outline.freeTrueType(gpa, tt);
    try testing.expectEqual(@as(usize, 1), tt.len);
    try testing.expectEqualSlices(write.Point, &.{ .{ .x = 0, .y = 0 }, .{ .x = 1000, .y = 0 }, .{ .x = 1000, .y = 1000 }, .{ .x = 0, .y = 1000 } }, tt[0]);
    var far = [_]outline.Point{ .{ .p = .{ 0, 0 } }, .{ .p = .{ 40000, 0 } }, .{ .p = .{ 0, 1 } } };
    var fcs = [_][]outline.Point{&far};
    try testing.expectError(error.CoordinateOutOfRange, outline.toTrueType(gpa, .{ .contours = &fcs }));
}
