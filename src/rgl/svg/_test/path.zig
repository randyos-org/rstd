//! Tests: path data and transform lists read into pen moves.

const std = @import("std");
const svg = @import("../__root__.zig");
const outline = @import("../../font/outline/__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;
const V2 = outline.V2;

/// The commands of the one shape of a document holding `body`.
fn commandsOf(body: []const u8) ![]svg.Command {
    var buf: [1024]u8 = undefined;
    const doc = try std.mem.print(&buf, "<svg viewBox=\"0 0 100 100\">{s}</svg>", .{body});
    var img = try svg.Image.read(gpa, doc, null);
    defer img.deinit();
    try testing.expectEqual(@as(usize, 1), img.shapes.len);
    return gpa.dupe(svg.Command, img.shapes[0].commands);
}

fn expectPath(want: []const svg.Command, d: []const u8) !void {
    var buf: [512]u8 = undefined;
    const got = try commandsOf(try std.mem.print(&buf, "<path d=\"{s}\"/>", .{d}));
    defer gpa.free(got);
    try testing.expectEqualSlices(svg.Command, want, got);
}

test "svg: a square, absolute and relative" {
    const square = [_]svg.Command{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 0 } }, .{ .line = .{ 10, 10 } }, .{ .line = .{ 0, 10 } }, .close };
    try expectPath(&square, "M0 0 H10 V10 H0 Z");
    try expectPath(&square, "m0,0 h10 v10 h-10 z");
    try expectPath(&square, "M0,0 10,0 10,10 0,10z");
    try expectPath(&square, "M0 0l10 0 0 10-10 0Z");
}

test "svg: numbers run together, exponents and a new contour after a close" {
    try expectPath(&.{ .{ .move = .{ 1, -2.5 } }, .{ .line = .{ 0.5, 0.5 } }, .{ .line = .{ 30, 4 } }, .close, .{ .move = .{ 1, -2.5 } }, .{ .line = .{ 2, -2.5 } } }, "M1-2.5.5.5L3e1,4zh1");
}

test "svg: smooth curves reflect the last control" {
    try expectPath(&.{
        .{ .move = .{ 0, 0 } },
        .{ .cubic = .{ .{ 0, 10 }, .{ 10, 10 }, .{ 10, 0 } } },
        .{ .cubic = .{ .{ 10, -10 }, .{ 20, -10 }, .{ 20, 0 } } },
        .{ .quad = .{ .{ 25, 10 }, .{ 30, 0 } } },
        .{ .quad = .{ .{ 35, -10 }, .{ 40, 0 } } },
        .{ .cubic = .{ .{ 40, 0 }, .{ 50, 5 }, .{ 50, 0 } } },
    }, "M0 0C0 10 10 10 10 0S20-10 20 0Q25 10 30 0T40 0s10 5 10 0");
}

test "svg: an arc is quarter turns of cubic curves" {
    const got = try commandsOf("<path d=\"M10 0A10 10 0 0 1 -10 0\"/>");
    defer gpa.free(got);
    try testing.expectEqual(@as(usize, 3), got.len);
    const end = got[2].cubic[2];
    try testing.expectEqual(V2{ -10, 0 }, end);
    // the sweep flag set turns through positive y (down in SVG)
    try testing.expectApproxEqAbs(@as(f64, 10), got[1].cubic[2][1], 1e-9);
    // an arc to itself or with no radius is a line
    try expectPath(&.{ .{ .move = .{ 0, 0 } }, .{ .line = .{ 5, 5 } } }, "M0 0a0 3 0 1 0 5 5");
    // flags run together with the numbers
    const tight = try commandsOf("<path d=\"M10 0a10 10 0 01-20 0\"/>");
    defer gpa.free(tight);
    try testing.expectEqualSlices(svg.Command, got, tight);
}

test "svg: bad path data is refused" {
    var diag: svg.Diagnostic = .{};
    try testing.expectError(error.PathInvalid, svg.Image.read(gpa, "<svg viewBox=\"0 0 1 1\"><path d=\"L0 0\"/></svg>", &diag));
    try testing.expectEqualStrings("d", diag.found);
    try testing.expectError(error.PathInvalid, svg.Image.read(gpa, "<svg viewBox=\"0 0 1 1\"><path d=\"M0 0 L1\"/></svg>", null));
    try testing.expectError(error.PathInvalid, svg.Image.read(gpa, "<svg viewBox=\"0 0 1 1\"><path d=\"M0 0 A1 1 0 2 0 1 1\"/></svg>", null));
}

test "svg: transform lists" {
    const m = try svg.parseTransform("translate(5,0) scale(2)");
    try testing.expectEqual(V2{ 7, 2 }, m.apply(.{ 1, 1 }));
    const r = try svg.parseTransform("rotate(90 1 1)");
    const p = r.apply(.{ 2, 1 });
    try testing.expectApproxEqAbs(@as(f64, 1), p[0], 1e-12);
    try testing.expectApproxEqAbs(@as(f64, 2), p[1], 1e-12);
    const k = try svg.parseTransform(" matrix(1 0 0 1 3 4),translate(1)");
    try testing.expectEqual(V2{ 4, 4 }, k.apply(.{ 0, 0 }));
    try testing.expectError(error.TransformInvalid, svg.parseTransform("scale(1,2,3)"));
    try testing.expectError(error.TransformInvalid, svg.parseTransform("perspective(2)"));
    try testing.expectError(error.TransformInvalid, svg.parseTransform("scale(2"));
}
