//! A gradient of `COLR` made ready to be asked its color at a point: its
//! stops in order, in linear light with premultiplied alpha, and the
//! geometry that gives a point's place on the color line.

const std = @import("std");
const rstd = @import("rstd");
const paint = @import("../../sfnt/tables/colr/paint.zig");
const color = rstd.rgl.color;
const V4 = rstd.rgl.font.render.color.composite.V4;

const V2 = @Vector(2, f64);

const Gradient = @This();

stops: []const Stop,
extend: paint.Extend,
shape: Shape,

pub const Stop = struct {
    offset: f64,
    /// Linear light, premultiplied.
    color: V4,
};

pub const Shape = union(enum) {
    /// At `p`: (p - p0) . along.
    linear: struct { p0: V2, along: V2 },
    radial: struct { c0: V2, r0: f64, dc: V2, dr: f64 },
    /// Degrees.
    sweep: struct { center: V2, start: f64, span: f64 },
};

/// The shape of a linear gradient from `p0` to `p1` whose colors run
/// parallel to `p0` `p2`; null for a line that has none.
pub fn linear(p0: V2, p1: V2, p2: V2) ?Shape {
    const a = p1 - p0;
    const b = p2 - p0;
    const across: V2 = .{ b[1], -b[0] };
    const bb = dot(b, b);
    if (bb == 0) return null;
    // p1 projected on the line through p0 across p0 p2
    const p3 = across * @as(V2, @splat(dot(a, across) / bb));
    const len = dot(p3, p3);
    if (len < 1e-9) return null;
    return .{ .linear = .{ .p0 = p0, .along = p3 / @as(V2, @splat(len)) } };
}

/// Puts `stops` in the order of their offsets, equal ones as they were.
pub fn sort(stops: []Stop) void {
    std.sort.insertion(Stop, stops, {}, struct {
        fn less(_: void, a: Stop, b: Stop) bool {
            return a.offset < b.offset;
        }
    }.less);
}

/// Whether it draws anything: a color line of no length that repeats does not.
pub fn draws(self: Gradient) bool {
    if (self.stops.len == 0) return false;
    return self.extend == .pad or self.last().offset > self.stops[0].offset;
}

fn last(self: Gradient) Stop {
    return self.stops[self.stops.len - 1];
}

/// The color at `p`, sRGB-encoded with premultiplied alpha; nothing where
/// the gradient does not reach.
pub fn at(self: Gradient, p: V2) V4 {
    const t = switch (self.shape) {
        .linear => |g| dot(p - g.p0, g.along),
        .radial => |g| radialAt(g.c0, g.r0, g.dc, g.dr, p) orelse return @splat(0),
        .sweep => |g| t: {
            const d = p - g.center;
            var angle = std.math.radiansToDegrees(std.math.atan2(d[1], d[0]));
            if (angle < 0) angle += 360;
            if (g.span == 0) break :t if (angle < g.start) -std.math.inf(f64) else std.math.inf(f64);
            break :t (angle - g.start) / g.span;
        },
    };
    return encode(self.along(t));
}

/// The color line's color at `t`, linear with premultiplied alpha.
fn along(self: Gradient, t_in: f64) V4 {
    const first = self.stops[0].offset;
    const span = self.last().offset - first;
    var t = t_in;
    switch (self.extend) {
        .pad => {},
        .repeat => t = first + @mod(t - first, span),
        .reflect => {
            const u = @mod(t - first, 2 * span);
            t = first + if (u > span) 2 * span - u else u;
        },
    }
    if (t < first) return self.stops[0].color;
    // the last stop at or before `t`
    var i = self.stops.len - 1;
    while (self.stops[i].offset > t) i -= 1;
    if (i + 1 == self.stops.len) return self.stops[i].color;
    const a = self.stops[i];
    const b = self.stops[i + 1];
    const k: V4 = @splat(@floatCast((t - a.offset) / (b.offset - a.offset)));
    return a.color + (b.color - a.color) * k;
}

/// The largest w whose circle, `c0 + w dc` of radius `r0 + w dr`, passes
/// through `p` with a radius above 0.
fn radialAt(c0: V2, r0: f64, dc: V2, dr: f64, p: V2) ?f64 {
    const pd = p - c0;
    const a = dot(dc, dc) - dr * dr;
    const b = dot(pd, dc) + r0 * dr;
    const c = dot(pd, pd) - r0 * r0;
    if (@abs(a) < 1e-9) {
        if (b == 0) return null;
        const w = c / (2 * b);
        return if (r0 + w * dr > 0) w else null;
    }
    const disc = b * b - a * c;
    if (disc < 0) return null;
    const root = @sqrt(disc);
    const w1 = (b + root) / a;
    const w2 = (b - root) / a;
    const hi = @max(w1, w2);
    if (r0 + hi * dr > 0) return hi;
    const lo = @min(w1, w2);
    return if (r0 + lo * dr > 0) lo else null;
}

fn encode(c: V4) V4 {
    if (c[3] <= 0) return @splat(0);
    const law = color.SrgbStd.gamma_law;
    var out: V4 = .{ 0, 0, 0, c[3] };
    inline for (0..3) |i| out[i] = color.gammaEncodeChannel(law, std.math.clamp(c[i] / c[3], 0, 1)) * c[3];
    return out;
}

fn dot(a: V2, b: V2) f64 {
    return @reduce(.Add, a * b);
}
