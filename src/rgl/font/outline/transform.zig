//! Affine transforms of outlines, and an outline's exact box.

const std = @import("std");
const types = @import("types.zig");

const V2 = types.V2;
const Outline = types.Outline;

/// `x' = a x + c y + e`, `y' = b x + d y + f`, as SVG's `matrix(a b c d e f)`.
pub const Affine = struct {
    a: f64 = 1,
    b: f64 = 0,
    c: f64 = 0,
    d: f64 = 1,
    e: f64 = 0,
    f: f64 = 0,

    pub const identity: Affine = .{};

    pub fn scale(sx: f64, sy: f64) Affine {
        return .{ .a = sx, .d = sy };
    }

    pub fn translate(tx: f64, ty: f64) Affine {
        return .{ .e = tx, .f = ty };
    }

    pub fn rotate(degrees: f64) Affine {
        const r = std.math.degreesToRadians(degrees);
        return .{ .a = @cos(r), .b = @sin(r), .c = -@sin(r), .d = @cos(r) };
    }

    pub fn skewX(degrees: f64) Affine {
        return .{ .c = @tan(std.math.degreesToRadians(degrees)) };
    }

    pub fn skewY(degrees: f64) Affine {
        return .{ .b = @tan(std.math.degreesToRadians(degrees)) };
    }

    /// `self` after `first`: a point goes through `first`, then `self`.
    pub fn after(self: Affine, first: Affine) Affine {
        return .{
            .a = self.a * first.a + self.c * first.b,
            .b = self.b * first.a + self.d * first.b,
            .c = self.a * first.c + self.c * first.d,
            .d = self.b * first.c + self.d * first.d,
            .e = self.a * first.e + self.c * first.f + self.e,
            .f = self.b * first.e + self.d * first.f + self.f,
        };
    }

    pub fn apply(self: Affine, p: V2) V2 {
        return .{ self.a * p[0] + self.c * p[1] + self.e, self.b * p[0] + self.d * p[1] + self.f };
    }

    /// Null for one that flattens the plane.
    pub fn inverse(self: Affine) ?Affine {
        const det = self.a * self.d - self.b * self.c;
        if (det == 0 or !std.math.isFinite(det)) return null;
        const a = self.d / det;
        const b = -self.b / det;
        const c = -self.c / det;
        const d = self.a / det;
        return .{ .a = a, .b = b, .c = c, .d = d, .e = -(a * self.e + c * self.f), .f = -(b * self.e + d * self.f) };
    }

    /// Whether it flips the plane, which reverses each contour's direction.
    pub fn flips(self: Affine) bool {
        return self.a * self.d - self.b * self.c < 0;
    }
};

/// Moves every point of `outline` by `m`, in place.
pub fn apply(outline: Outline, m: Affine) void {
    for (outline.contours) |c| for (c) |*p| {
        p.p = m.apply(p.p);
    };
}

/// The box of the curves themselves, their extremes included, not of their
/// control points; null for an empty outline.
pub fn box(outline: Outline) ?types.Box {
    var b: ?types.Box = null;
    for (outline.contours) |c| {
        var it = segments(c);
        while (it.next()) |seg| {
            include(&b, seg.from);
            if (seg.control) |ctrl| {
                const den = seg.from - @as(V2, @splat(2)) * ctrl + seg.to;
                const num = seg.from - ctrl;
                for ([2]f64{ num[0], num[1] }, [2]f64{ den[0], den[1] }) |n, d| {
                    if (d == 0) continue;
                    const t = n / d;
                    if (t <= 0 or t >= 1) continue;
                    const u = 1 - t;
                    include(&b, seg.from * @as(V2, @splat(u * u)) + ctrl * @as(V2, @splat(2 * u * t)) + seg.to * @as(V2, @splat(t * t)));
                }
            }
        }
    }
    return b;
}

fn include(b: *?types.Box, p: V2) void {
    if (b.*) |*x| {
        x.min = @min(x.min, p);
        x.max = @max(x.max, p);
    } else b.* = .{ .min = p, .max = p };
}

/// A line (no control) or a quadratic curve of a contour.
pub const Segment = struct { from: V2, control: ?V2, to: V2 };

/// The segments of a closed contour, with the on-curve points that two
/// off-curve points in a row imply.
pub fn segments(contour: []const types.Point) SegmentIterator {
    return .{ .points = contour };
}

pub const SegmentIterator = struct {
    points: []const types.Point,
    /// The points after the start, `base` onward, wrapping, `count` of them;
    /// the contour ends back at `start`.
    base: usize = 0,
    count: usize = 0,
    idx: usize = 0,
    start: V2 = .{ 0, 0 },
    from: V2 = .{ 0, 0 },
    begun: bool = false,

    pub fn next(it: *SegmentIterator) ?Segment {
        const n = it.points.len;
        if (n == 0) return null;
        if (!it.begun) {
            it.begun = true;
            // begin at an on-curve point, or at the one implied before the first
            const first = for (it.points, 0..) |p, k| {
                if (p.on_curve) break k;
            } else n;
            if (first < n) {
                it.start = it.points[first].p;
                it.base = first + 1;
                it.count = n - 1;
            } else {
                it.start = mid(it.points[n - 1].p, it.points[0].p);
                it.count = n;
            }
            it.from = it.start;
        }
        if (it.idx > it.count) return null;
        const p = it.at(it.idx);
        if (p.on_curve) {
            it.idx += 1;
            return it.step(null, p.p);
        }
        const q = it.at(it.idx + 1);
        if (q.on_curve) {
            it.idx += 2;
            return it.step(p.p, q.p);
        }
        it.idx += 1;
        return it.step(p.p, mid(p.p, q.p));
    }

    /// The `i`th point after the start; the start itself at `count`.
    fn at(it: *const SegmentIterator, i: usize) types.Point {
        if (i >= it.count) return .{ .p = it.start };
        return it.points[(it.base + i) % it.points.len];
    }

    fn step(it: *SegmentIterator, control: ?V2, to: V2) Segment {
        const seg: Segment = .{ .from = it.from, .control = control, .to = to };
        it.from = to;
        return seg;
    }
};

fn mid(a: V2, b: V2) V2 {
    return (a + b) * @as(V2, @splat(0.5));
}
