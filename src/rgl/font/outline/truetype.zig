//! An outline made the TrueType writer's contours: points that lie on a
//! straight line dropped, on-curve points that two off-curve ones imply
//! dropped, then rounded to whole units. After svg2ttf's `generateTTF`
//! (fontello/svg2ttf `lib/ttf.js` and `lib/ttf/utils.js`, MIT, Copyright
//! (C) 2013-2015 by Vitaly Puzrin), with its tolerances: 0.3 units for the
//! line, 1.1 for the implied points (a unit of error once rounded).

const std = @import("std");
const rstd = @import("rstd");
const types = @import("types.zig");
const write = rstd.rgl.font.sfnt.write;

const Allocator = std.mem.Allocator;
const V2 = types.V2;
const Point = types.Point;

pub const Error = Allocator.Error || error{CoordinateOutOfRange};

/// The contours of `outline` for `sfnt.write`, owned by the caller (free
/// each and the slice with `free`).
pub fn contours(gpa: Allocator, outline: types.Outline) Error![]const []const write.Point {
    var out: std.ArrayList([]const write.Point) = .empty;
    defer out.deinit(gpa);
    errdefer for (out.items) |c| gpa.free(c);
    var work: std.ArrayList(Point) = .empty;
    defer work.deinit(gpa);
    for (outline.contours) |c| {
        work.clearRetainingCapacity();
        try work.appendSlice(gpa, c);
        // one pass is not enough, as svg2ttf finds
        simplify(&work, 0.3);
        simplify(&work, 0.3);
        interpolate(&work, 1.1);
        const pts = try gpa.alloc(write.Point, work.items.len);
        errdefer gpa.free(pts);
        var n: usize = 0;
        for (work.items) |p| {
            const q: write.Point = .{ .x = try round(p.p[0]), .y = try round(p.p[1]), .on_curve = p.on_curve };
            // a point rounded onto the one before is no point at all
            if (n > 0 and pts[n - 1].x == q.x and pts[n - 1].y == q.y and pts[n - 1].on_curve == q.on_curve) continue;
            pts[n] = q;
            n += 1;
        }
        if (n > 1 and pts[0].x == pts[n - 1].x and pts[0].y == pts[n - 1].y and pts[n - 1].on_curve) n -= 1;
        if (n < 3) {
            gpa.free(pts);
            continue;
        }
        try out.append(gpa, try shrink(gpa, pts, n));
    }
    return out.toOwnedSlice(gpa);
}

pub fn free(gpa: Allocator, cs: []const []const write.Point) void {
    for (cs) |c| gpa.free(c);
    gpa.free(cs);
}

fn shrink(gpa: Allocator, pts: []write.Point, n: usize) Allocator.Error![]const write.Point {
    if (n == pts.len) return pts;
    defer gpa.free(pts);
    return gpa.dupe(write.Point, pts[0..n]);
}

fn round(v: f64) error{CoordinateOutOfRange}!i16 {
    const r = @round(v);
    if (!(r >= std.math.minInt(i16) and r <= std.math.maxInt(i16))) return error.CoordinateOutOfRange;
    return @intFromFloat(r);
}

/// `simplify`: drops a point, on or off the curve, between two on-curve
/// points that it lies on the line between, within `accuracy`.
fn simplify(c: *std.ArrayList(Point), accuracy: f64) void {
    if (c.items.len < 4) return;
    var i: usize = c.items.len - 2;
    while (i > 1) : (i -= 1) {
        const prev = c.items[i - 1];
        const next = c.items[i + 1];
        if (prev.on_curve and next.on_curve and inLine(prev.p, c.items[i].p, next.p, accuracy)) _ = c.orderedRemove(i);
    }
}

/// `interpolate`: drops an on-curve point halfway between the off-curve
/// points around it, within `accuracy`, which TrueType implies.
fn interpolate(c: *std.ArrayList(Point), accuracy: f64) void {
    const items = c.items;
    if (items.len < 3) return;
    // judged against the points as they were, then removed
    var n: usize = 1;
    var prev = items[0];
    for (1..items.len - 1) |i| {
        const p = items[i];
        const next = items[i + 1];
        const implied = !prev.on_curve and p.on_curve and !next.on_curve and
            dist((prev.p + next.p) * @as(V2, @splat(0.5)) - p.p) < accuracy;
        prev = p;
        if (implied) continue;
        items[n] = p;
        n += 1;
    }
    items[n] = items[items.len - 1];
    c.shrinkRetainingCapacity(n + 1);
}

fn dist(v: V2) f64 {
    return @sqrt(sq(v));
}

/// `isInLine`: `m` between `p1` and `p2`, within `accuracy` of their line.
fn inLine(p1: V2, m: V2, p2: V2, accuracy: f64) bool {
    const a = sq(p1 - m);
    const b = sq(p2 - m);
    const c = sq(p1 - p2);
    if (a > b + c or b > a + c) return false;
    const cross = (p1[0] - m[0]) * (p2[1] - m[1]) - (p2[0] - m[0]) * (p1[1] - m[1]);
    return @sqrt(cross * cross / c) < accuracy;
}

fn sq(v: V2) f64 {
    return v[0] * v[0] + v[1] * v[1];
}
