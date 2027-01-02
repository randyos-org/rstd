//! An SVG elliptical arc as cubic curves, each under a quarter turn. Ported
//! from fontello/svgpath `lib/a2c.js` (MIT, Copyright (C) 2013-2015 by Vitaly
//! Puzrin), after the SVG 1.1 implementation notes (F.6.5).

const std = @import("std");
const rstd = @import("rstd");
const outline = rstd.rgl.font.outline;

const V2 = outline.V2;
const tau: f64 = 2 * std.math.pi;

/// sin^2 of half a turn of pi / 1e6: arcs with less sweep are their chord
/// (a2c's `TINY_LAMBDA`, after Skia's `SkPathBuilder::arcTo`).
const tiny_lambda = sq(@sin(std.math.pi / 2e6));

/// One cubic curve: its two controls and its end.
pub const Cubic = [3]V2;

/// The cubic curves of the arc from `from` to `to`, at most four, into
/// `out`; none when the arc is a line (equal ends, a zero radius, or a
/// sweep too small to tell from its chord).
pub fn toCubics(from: V2, to: V2, radii: V2, rotation: f64, large: bool, sweep: bool, out: *[4]Cubic) []const Cubic {
    const sin_phi = @sin(rotation * tau / 360);
    const cos_phi = @cos(rotation * tau / 360);
    const x1p = cos_phi * (from[0] - to[0]) / 2 + sin_phi * (from[1] - to[1]) / 2;
    const y1p = -sin_phi * (from[0] - to[0]) / 2 + cos_phi * (from[1] - to[1]) / 2;
    if (x1p == 0 and y1p == 0) return out[0..0];
    if (radii[0] == 0 or radii[1] == 0) return out[0..0];
    var rx = @abs(radii[0]);
    var ry = @abs(radii[1]);
    // radii too small to reach are scaled up
    const lambda = sq(x1p) / sq(rx) + sq(y1p) / sq(ry);
    if (lambda > 1) {
        rx *= @sqrt(lambda);
        ry *= @sqrt(lambda);
    }
    if (!large and lambda < tiny_lambda) return out[0..0];
    const cc = center(from, to, large, sweep, rx, ry, sin_phi, cos_phi);
    const segments: usize = @max(@as(usize, @intFromFloat(@ceil(@abs(cc.delta) / (tau / 4)))), 1);
    const delta = cc.delta / @as(f64, @floatFromInt(segments));
    var theta = cc.theta;
    for (out[0..segments]) |*c| {
        const u = unitArc(theta, delta);
        for (c, 0..) |*p, i| {
            const x = u[2 * i + 2] * rx;
            const y = u[2 * i + 3] * ry;
            p.* = .{ cos_phi * x - sin_phi * y + cc.x, sin_phi * x + cos_phi * y + cc.y };
        }
        theta += delta;
    }
    // the last end is the end given, whatever the rounding
    out[segments - 1][2] = to;
    return out[0..segments];
}

const Center = struct { x: f64, y: f64, theta: f64, delta: f64 };

/// `get_arc_center`: from end points to the center, the start angle and the
/// sweep.
fn center(from: V2, to: V2, large: bool, sweep: bool, rx: f64, ry: f64, sin_phi: f64, cos_phi: f64) Center {
    const x1p = cos_phi * (from[0] - to[0]) / 2 + sin_phi * (from[1] - to[1]) / 2;
    const y1p = -sin_phi * (from[0] - to[0]) / 2 + cos_phi * (from[1] - to[1]) / 2;
    const rx_sq = rx * rx;
    const ry_sq = ry * ry;
    // rounding can make it a little below zero
    var radicant = @max(rx_sq * ry_sq - rx_sq * sq(y1p) - ry_sq * sq(x1p), 0);
    radicant /= rx_sq * sq(y1p) + ry_sq * sq(x1p);
    radicant = @sqrt(radicant) * @as(f64, if (large == sweep) -1 else 1);
    const cxp = radicant * rx / ry * y1p;
    const cyp = radicant * -ry / rx * x1p;
    const v1x = (x1p - cxp) / rx;
    const v1y = (y1p - cyp) / ry;
    const v2x = (-x1p - cxp) / rx;
    const v2y = (-y1p - cyp) / ry;
    var delta = unitVectorAngle(v1x, v1y, v2x, v2y);
    if (!sweep and delta > 0) delta -= tau;
    if (sweep and delta < 0) delta += tau;
    return .{
        .x = cos_phi * cxp - sin_phi * cyp + (from[0] + to[0]) / 2,
        .y = sin_phi * cxp + cos_phi * cyp + (from[1] + to[1]) / 2,
        .theta = unitVectorAngle(1, 0, v1x, v1y),
        .delta = delta,
    };
}

fn unitVectorAngle(ux: f64, uy: f64, vx: f64, vy: f64) f64 {
    const sign: f64 = if (ux * vy - uy * vx < 0) -1 else 1;
    const dot = std.math.clamp(ux * vx + uy * vy, -1, 1);
    return sign * std.math.acos(dot);
}

/// `approximate_unit_arc`: the cubic of a unit circle's arc, as its start,
/// controls and end.
fn unitArc(theta: f64, delta: f64) [8]f64 {
    const alpha = 4.0 / 3.0 * @tan(delta / 4);
    const x1 = @cos(theta);
    const y1 = @sin(theta);
    const x2 = @cos(theta + delta);
    const y2 = @sin(theta + delta);
    return .{ x1, y1, x1 - y1 * alpha, y1 + x1 * alpha, x2 + y2 * alpha, y2 - x2 * alpha, x2, y2 };
}

fn sq(v: f64) f64 {
    return v * v;
}
