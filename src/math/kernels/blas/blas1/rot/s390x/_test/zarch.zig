//! Tests of zarch's `rot` ports (`../zarch.zig`) against upstream's
//! `kernel/zarch/{s,d,c,z}rot.c`, bit for bit, on any machine, under both
//! contraction policies: the 256-byte blocks and the rest, unit and strided,
//! zero `c` or `s` included.

const std = @import("std");
const fma = @import("../../../../fma.zig");
const check = @import("../../../../_test/check.zig");
const bitwise = @import("../../../../_test/bitwise.zig");
const util = @import("../../../../util.zig");
const zarch = @import("../zarch.zig");

const Slot = util.Slot;

/// Upstream's result for one float pair, in the block or in the C.
fn model(comptime F: type, comptime fuse: bool, block: bool, x: F, y: F, c: F, s: F) [2]F {
    if (block) return .{ @mulAdd(F, y, s, x * c), @mulAdd(F, y, c, -(x * s)) };
    return .{ fma.madd(fuse, F, c, x, s * y), fma.madd(fuse, F, c, y, -(s * x)) };
}

test "zarch's rot ports give upstream's bits, on any machine" {
    inline for (.{ .{ f32, Slot.srot_k, 1 }, .{ f64, Slot.drot_k, 1 }, .{ f32, Slot.csrot_k, 2 }, .{ f64, Slot.zdrot_k, 2 } }) |r| {
        const F = r[0];
        const w = r[2];
        const per = 256 / @sizeOf(F) / w;
        const cs = [_][2]F{ .{ 0, 0 }, .{ 0.6, 0 }, .{ 0, 0.8 }, .{ 0.6, 0.8 }, .{ -0.6, 0.8 }, .{ 1, 1 } };
        inline for (.{ false, true }) |fuse| {
            const kern = zarch.With(fuse).entry(r[1]);
            var x: [3 * 2 * 140]F = undefined;
            var y: [3 * 2 * 140]F = undefined;
            var x0: [3 * 2 * 140]F = undefined;
            var y0: [3 * 2 * 140]F = undefined;
            for (cs) |p| for ([_]usize{ 0, 1, 7, per - 1, per, per + 3, 2 * per + 5 }) |n| for ([_]usize{ 1, 2, 3 }) |inc| {
                if (n * inc * w > x.len) continue;
                check.fillMixed(F, &x0, n + inc);
                check.fillMixed(F, &y0, 2 * n + inc);
                if (n > 4) {
                    x0[1] = -0.0;
                    y0[3] = std.math.inf(F);
                }
                x = x0;
                y = y0;
                _ = kern(@intCast(n), &x, @intCast(inc), &y, @intCast(inc), p[0], p[1]);
                const whole = if (inc == 1) (n - n % per) * w else 0;
                for (0..n) |e| for (0..w) |q| {
                    const f = e * inc * w + q;
                    const want = model(F, fuse, f < whole, x0[f], y0[f], p[0], p[1]);
                    try bitwise.expectBits(F, want[0], x[f], @tagName(r[1]) ++ " x", n, inc);
                    try bitwise.expectBits(F, want[1], y[f], @tagName(r[1]) ++ " y", n, inc);
                };
            };
        }
    }
}
