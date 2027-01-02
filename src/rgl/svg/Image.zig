//! An SVG file's filled shapes and view box, and their outline in any units.

const std = @import("std");
const rstd = @import("rstd");
const outline = rstd.rgl.font.outline;
const types = @import("types.zig");
const read_ = @import("read.zig");

const Allocator = std.mem.Allocator;
const V2 = outline.V2;
const Point = outline.Point;

const Image = @This();

arena: std.heap.ArenaAllocator,
view: types.View,
shapes: []const types.Shape,

/// Reads the SVG file `src`; on a refusal, `diag` (if given) names what
/// was found and where.
pub fn read(gpa: Allocator, src: []const u8, diag: ?*types.Diagnostic) types.Error!Image {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    var scratch: types.Diagnostic = .{};
    const r = try read_.read(arena.allocator(), src, diag orelse &scratch);
    return .{ .arena = arena, .view = r.view, .shapes = r.shapes };
}

pub fn deinit(self: *Image) void {
    self.arena.deinit();
    self.* = undefined;
}

/// The shapes as one outline, owned by the caller, each point through `m`
/// (which takes the view to the outline's units, y up), cubic curves within
/// `error_bound` of those units. TrueType fills by the nonzero rule, with
/// outer contours clockwise: each shape's contours are turned so that what
/// it fills winds clockwise once, by the depth of each among the others for
/// `evenodd` (for contours that do not cross).
pub fn outlineOf(self: Image, gpa: Allocator, m: outline.Affine, error_bound: f64) Allocator.Error!outline.Outline {
    var all: std.ArrayList([]Point) = .empty;
    defer all.deinit(gpa);
    errdefer for (all.items) |c| gpa.free(c);
    for (self.shapes) |shape| {
        var b: outline.Builder = .init(gpa, error_bound);
        defer b.deinit();
        for (shape.commands) |cmd| switch (cmd) {
            .move => |p| try b.moveTo(m.apply(p)),
            .line => |p| try b.lineTo(m.apply(p)),
            .quad => |q| try b.quadTo(m.apply(q[0]), m.apply(q[1])),
            .cubic => |c| try b.cubicTo(m.apply(c[0]), m.apply(c[1]), m.apply(c[2])),
            .close => try b.close(),
        };
        const o = try b.finish();
        defer gpa.free(o.contours);
        var kept = false;
        errdefer if (!kept) for (o.contours) |c| gpa.free(c);
        try orient(gpa, o.contours, shape.rule);
        try all.appendSlice(gpa, o.contours);
        kept = true;
    }
    return .{ .contours = try all.toOwnedSlice(gpa) };
}

fn orient(gpa: Allocator, contours: [][]Point, rule: types.FillRule) Allocator.Error!void {
    switch (rule) {
        .nonzero => {
            // the shape's contours together: holes wind against the outer ones
            var total: f64 = 0;
            for (contours) |c| total += area(c);
            if (total > 0) for (contours) |c| std.mem.reverse(Point, c);
        },
        .evenodd => {
            const polys = try gpa.alloc([]V2, contours.len);
            defer gpa.free(polys);
            var made: usize = 0;
            defer for (polys[0..made]) |p| gpa.free(p);
            for (contours, polys) |c, *p| {
                p.* = try flatten(gpa, c);
                made += 1;
            }
            for (contours, 0..) |c, i| {
                var depth: usize = 0;
                for (polys, 0..) |p, j| {
                    if (j != i and inside(polys[i][0], p)) depth += 1;
                }
                // filled (even depth) clockwise, that is negative area; holes the other way
                const want_negative = depth % 2 == 0;
                if ((area(c) < 0) != want_negative) std.mem.reverse(Point, c);
            }
        },
    }
}

/// The signed area, counterclockwise positive with y up: the chords'
/// shoelace and, for each curve, two thirds of its control triangle.
fn area(c: []const Point) f64 {
    var a: f64 = 0;
    var it = outline.segments(c);
    while (it.next()) |s| {
        a += cross(s.from, s.to) / 2;
        if (s.control) |ctrl| a += cross(ctrl - s.from, s.to - s.from) / 3;
    }
    return a;
}

fn cross(a: V2, b: V2) f64 {
    return a[0] * b[1] - a[1] * b[0];
}

/// The contour as a polygon, each curve in eight chords.
fn flatten(gpa: Allocator, c: []const Point) Allocator.Error![]V2 {
    var pts: std.ArrayList(V2) = .empty;
    errdefer pts.deinit(gpa);
    var it = outline.segments(c);
    while (it.next()) |s| {
        try pts.append(gpa, s.from);
        const ctrl = s.control orelse continue;
        for (1..8) |k| {
            const t: f64 = @as(f64, @floatFromInt(k)) / 8;
            const u = 1 - t;
            try pts.append(gpa, s.from * @as(V2, @splat(u * u)) + ctrl * @as(V2, @splat(2 * u * t)) + s.to * @as(V2, @splat(t * t)));
        }
    }
    if (pts.items.len == 0) try pts.append(gpa, .{ 0, 0 });
    return pts.toOwnedSlice(gpa);
}

/// Whether `p` is inside the polygon, by the crossings of a ray to the right.
fn inside(p: V2, poly: []const V2) bool {
    var in = false;
    var j = poly.len - 1;
    for (poly, 0..) |a, i| {
        const b = poly[j];
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) in = !in;
        j = i;
    }
    return in;
}
