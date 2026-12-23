//! Cubic curves to quadratic ones: each cubic split at its inflections,
//! then each piece into the fewest quadratic curves (up to eight) whose
//! distance from it, both ways, stays within an error bound. Ported from
//! fontello/cubic2quad `index.js` (MIT, Copyright (C) 2015 by Vitaly
//! Puzrin), as svg2ttf uses it.

const std = @import("std");
const types = @import("types.zig");

const V2 = types.V2;

/// Determinants below this are zero (cubic2quad's `epsilon`).
const epsilon = 1e-16;

/// One quadratic piece: its control point and its end.
pub const Quad = struct { control: V2, end: V2 };

/// At most this many pieces per cubic: three inflection-free parts of at
/// most eight pieces each.
pub const max_quads = 3 * 8;

/// The quadratic pieces from `p1` through `c1` and `c2` to `p2`, each within
/// `error_bound` of it, into `out`; returns how many.
pub fn toQuads(p1: V2, c1: V2, c2: V2, p2: V2, error_bound: f64, out: *[max_quads]Quad) usize {
    var ts: [2]f64 = undefined;
    const inflections = solveInflections(p1, c1, c2, p2, &ts);
    var curve = [4]V2{ p1, c1, c2, p2 };
    var prev: f64 = 0;
    var n: usize = 0;
    for (inflections) |t| {
        // the remaining curve starts at the previous inflection
        const split = subdivide(curve, 1 - (1 - t) / (1 - prev));
        n += approximate(split[0], error_bound, out[n..]);
        curve = split[1];
        prev = t;
    }
    n += approximate(curve, error_bound, out[n..]);
    return n;
}

/// `_cubicToQuad`: the tangent method on 1 to 8 equal parts.
fn approximate(curve: [4]V2, error_bound: f64, out: []Quad) usize {
    const pc = powerCoefficients(curve);
    var pieces: [8][3]V2 = undefined;
    var count: usize = 1;
    while (count <= 8) : (count += 1) {
        const dt = 1 / @as(f64, @floatFromInt(count));
        for (0..count) |i| {
            const t: f64 = @as(f64, @floatFromInt(i)) * dt;
            pieces[i] = segment(pc, t, t + dt);
        }
        if (count == 1 and (dot(pieces[0][1] - curve[0], curve[1] - curve[0]) < 0 or dot(pieces[0][1] - curve[3], curve[2] - curve[3]) < 0)) {
            // concave where the curve is convex, or the other way
            continue;
        }
        if (count == 8 or close(pc, pieces[0..count], error_bound)) break;
    }
    for (pieces[0..count], out[0..count]) |p, *q| q.* = .{ .control = p[1], .end = p[2] };
    // the parts meet exactly where the cubic does
    out[count - 1].end = curve[3];
    return count;
}

const Power = [4]V2;

/// `a t^3 + b t^2 + c t + d`.
fn powerCoefficients(p: [4]V2) Power {
    const a = (p[3] - p[0]) + s(3) * (p[1] - p[2]);
    const b = s(3) * (p[0] + p[2]) - s(6) * p[1];
    const c = s(3) * (p[1] - p[0]);
    return .{ a, b, c, p[0] };
}

fn at(pc: Power, t: f64) V2 {
    return ((pc[0] * s(t) + pc[1]) * s(t) + pc[2]) * s(t) + pc[3];
}

fn derivative(pc: Power, t: f64) V2 {
    return (pc[0] * s(3 * t) + pc[1] * s(2)) * s(t) + pc[2];
}

/// `processSegment`: the quadratic through `t1` and `t2` whose control is
/// where the tangents there meet.
fn segment(pc: Power, t1: f64, t2: f64) [3]V2 {
    const f1 = at(pc, t1);
    const f2 = at(pc, t2);
    const d1 = derivative(pc, t1);
    const d2 = derivative(pc, t2);
    const det = -d1[0] * d2[1] + d2[0] * d1[1];
    if (@abs(det) < 1e-8) return .{ f1, (f1 + f2) * s(0.5), f2 }; // a straight line
    const cx = (d1[0] * (f2[1] * d2[0] - f2[0] * d2[1]) + d2[0] * (f1[0] * d1[1] - f1[1] * d1[0])) / det;
    const cy = (d1[1] * (f2[1] * d2[0] - f2[0] * d2[1]) + d2[1] * (f1[0] * d1[1] - f1[1] * d1[0])) / det;
    return .{ f1, .{ cx, cy }, f2 };
}

/// `_isApproximationClose`: every piece near its part of the cubic.
fn close(pc: Power, pieces: []const [3]V2, error_bound: f64) bool {
    const dt = 1 / @as(f64, @floatFromInt(pieces.len));
    for (pieces, 0..) |p, i| {
        const t: f64 = @as(f64, @floatFromInt(i)) * dt;
        if (!pieceClose(pc, t, t + dt, p, error_bound)) return false;
    }
    return true;
}

/// `isSegmentApproximationClose`: eleven points of each curve, each within
/// the bound of the other's polyline.
fn pieceClose(pc: Power, tmin: f64, tmax: f64, q: [3]V2, error_bound: f64) bool {
    const n = 10;
    const qa = q[0] + q[2] - s(2) * q[1];
    const qb = s(2) * (q[1] - q[0]);
    var cubic: [n + 1]V2 = undefined;
    var quad: [n + 1]V2 = undefined;
    for (0..n + 1) |i| {
        const u: f64 = @as(f64, @floatFromInt(i)) / n;
        cubic[i] = at(pc, tmin + (tmax - tmin) * u);
        quad[i] = (qa * s(u) + qb) * s(u) + q[0];
    }
    const bound = error_bound * error_bound;
    return nearPolyline(cubic[1..n], &quad, bound) and nearPolyline(quad[1..n], &cubic, bound);
}

fn nearPolyline(points: []const V2, line: []const V2, bound_sq: f64) bool {
    for (points) |p| {
        var min: f64 = std.math.inf(f64);
        for (line[0 .. line.len - 1], line[1..]) |a, b| min = @min(min, distanceToSegmentSq(p, a, b));
        if (min > bound_sq) return false;
    }
    return true;
}

fn distanceToSegmentSq(p: V2, a: V2, b: V2) f64 {
    const ab = b - a;
    const len_sq = dot(ab, ab);
    const t: f64 = if (len_sq != 0) dot(p - a, ab) / len_sq else 0;
    const d = if (t <= 0) p - a else if (t >= 1) p - b else p - (a + ab * s(t));
    return dot(d, d);
}

/// The cubic split at `t` (de Casteljau).
fn subdivide(c: [4]V2, t: f64) [2][4]V2 {
    const u = s(1 - t);
    const v = s(t);
    const b = c[0] * u + c[1] * v;
    const m = c[1] * u + c[2] * v;
    const f = c[2] * u + c[3] * v;
    const cc = b * u + m * v;
    const e = m * u + f * v;
    const d = cc * u + e * v;
    return .{ .{ c[0], b, cc, d }, .{ d, e, f, c[3] } };
}

/// The cubic's inflections strictly inside it, in order.
fn solveInflections(p1: V2, c1: V2, c2: V2, p2: V2, out: *[2]f64) []const f64 {
    const x1 = p1[0];
    const y1 = p1[1];
    const x2 = c1[0];
    const y2 = c1[1];
    const x3 = c2[0];
    const y3 = c2[1];
    const x4 = p2[0];
    const y4 = p2[1];
    const p = -(x4 * (y1 - 2 * y2 + y3)) + x3 * (2 * y1 - 3 * y2 + y4) + x1 * (y2 - 2 * y3 + y4) - x2 * (y1 - 3 * y3 + 2 * y4);
    const q = x4 * (y1 - y2) + 3 * x3 * (-y1 + y2) + x2 * (2 * y1 - 3 * y3 + y4) - x1 * (2 * y2 - 3 * y3 + y4);
    const r = x3 * (y1 - y2) + x1 * (y2 - y3) + x2 * (-y1 + y3);
    var roots: [2]f64 = undefined;
    var n: usize = 0;
    for (quadSolve(p, q, r, &roots)) |t| {
        if (t > 1e-8 and t < 1 - 1e-8) {
            out[n] = t;
            n += 1;
        }
    }
    if (n == 2 and out[0] > out[1]) std.mem.swap(f64, &out[0], &out[1]);
    return out[0..n];
}

/// The real roots of `a x^2 + b x + c`.
fn quadSolve(a: f64, b: f64, c: f64, out: *[2]f64) []const f64 {
    if (a == 0) {
        if (b == 0) return out[0..0];
        out[0] = -c / b;
        return out[0..1];
    }
    const d = b * b - 4 * a * c;
    if (@abs(d) < epsilon) {
        out[0] = -b / (2 * a);
        return out[0..1];
    }
    if (d < 0) return out[0..0];
    const r = @sqrt(d);
    out[0] = (-b - r) / (2 * a);
    out[1] = (-b + r) / (2 * a);
    return out[0..2];
}

fn s(v: f64) V2 {
    return @splat(v);
}

fn dot(a: V2, b: V2) f64 {
    return a[0] * b[0] + a[1] * b[1];
}
