//! Tests: cubic curves made quadratic within their error bound.

const std = @import("std");
const rstd = @import("rstd");
const outline = rstd.rgl.font.outline;

const testing = std.testing;
const V2 = outline.V2;

fn cubicAt(p: [4]V2, t: f64) V2 {
    const u = 1 - t;
    return p[0] * @as(V2, @splat(u * u * u)) + p[1] * @as(V2, @splat(3 * u * u * t)) + p[2] * @as(V2, @splat(3 * u * t * t)) + p[3] * @as(V2, @splat(t * t * t));
}

fn quadAt(a: V2, c: V2, b: V2, t: f64) V2 {
    const u = 1 - t;
    return a * @as(V2, @splat(u * u)) + c * @as(V2, @splat(2 * u * t)) + b * @as(V2, @splat(t * t));
}

fn dot(a: V2, b: V2) f64 {
    return a[0] * b[0] + a[1] * b[1];
}

/// The distance from `p` to the nearest segment of `line`.
fn toPolyline(p: V2, line: []const V2) f64 {
    var min: f64 = std.math.inf(f64);
    for (line[0 .. line.len - 1], line[1..]) |a, b| {
        const ab = b - a;
        const len_sq = dot(ab, ab);
        const t = if (len_sq == 0) 0 else std.math.clamp(dot(p - a, ab) / len_sq, 0, 1);
        const d = p - (a + ab * @as(V2, @splat(t)));
        min = @min(min, dot(d, d));
    }
    return @sqrt(min);
}

/// Every sampled point of each curve lies within `bound` of the other's
/// dense polyline (plus a small margin for the sampling).
fn expectClose(p: [4]V2, quads: []const outline.Quad, bound: f64) !void {
    var qpts: std.ArrayList(V2) = .empty;
    defer qpts.deinit(testing.allocator);
    var from = p[0];
    for (quads) |q| {
        for (0..100) |i| try qpts.append(testing.allocator, quadAt(from, q.control, q.end, @as(f64, @floatFromInt(i)) / 100));
        from = q.end;
    }
    try qpts.append(testing.allocator, from);
    try testing.expectEqual(p[3], from);
    var cpts: [401]V2 = undefined;
    for (&cpts, 0..) |*c, i| c.* = cubicAt(p, @as(f64, @floatFromInt(i)) / 400);
    const margin = 1.1 * bound;
    for (cpts) |c| try testing.expect(toPolyline(c, qpts.items) <= margin);
    for (qpts.items) |q| try testing.expect(toPolyline(q, &cpts) <= margin);
}

test "outline: a cubic arc made quadratic within its bound" {
    // a quarter circle of radius 1000
    const k = 552.284749831;
    const p = [4]V2{ .{ 1000, 0 }, .{ 1000, k }, .{ k, 1000 }, .{ 0, 1000 } };
    var quads: [outline.max_quads]outline.Quad = undefined;
    const n = outline.toQuads(p[0], p[1], p[2], p[3], 0.3, &quads);
    try testing.expect(n >= 2 and n <= 8);
    try expectClose(p, quads[0..n], 0.3);
}

test "outline: a cubic with an inflection is split there" {
    const p = [4]V2{ .{ 0, 0 }, .{ 400, 600 }, .{ 600, -600 }, .{ 1000, 0 } };
    var quads: [outline.max_quads]outline.Quad = undefined;
    const n = outline.toQuads(p[0], p[1], p[2], p[3], 0.5, &quads);
    try testing.expect(n >= 2);
    try expectClose(p, quads[0..n], 0.5);
}

test "outline: a straight cubic is one piece" {
    const p = [4]V2{ .{ 0, 0 }, .{ 100, 100 }, .{ 200, 200 }, .{ 300, 300 } };
    var quads: [outline.max_quads]outline.Quad = undefined;
    const n = outline.toQuads(p[0], p[1], p[2], p[3], 0.3, &quads);
    try testing.expectEqual(@as(usize, 1), n);
    try expectClose(p, quads[0..n], 0.3);
}
