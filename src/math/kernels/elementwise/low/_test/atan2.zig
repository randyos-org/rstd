//! `atan2With`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `atan2` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_atan2 = @import("../atan2.zig");
const lc = @import("check2.zig");

/// `atan2(y, x)` in `f128`: `f64`'s, then Newton's steps on
/// `x sin t = y cos t`; `f64`'s where an input is zero, infinite or NaN.
fn ref(y: f128, x: f128) f128 {
    var t: f128 = std.math.atan2(@as(f64, @floatCast(y)), @as(f64, @floatCast(x)));
    if (y == 0 or x == 0 or !std.math.isFinite(x) or !std.math.isFinite(y)) return t;
    // scaled to 1 so neither overflows
    const m = @max(@abs(x), @abs(y));
    const a = x / m;
    const b = y / m;
    for (0..3) |_| t -= (a * @sin(t) - b * @cos(t)) / (a * @cos(t) + b * @sin(t));
    return t;
}

test "atan2With .low: within 2.13 ulp (f32), 1.97 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs, every pair of signs
    const r = [_][2]f64{ .{ 0, 10 }, .{ 0, 1 }, .{ 1, 100 }, .{ 1e6, 1e32 } };
    for (r) |q| try lc.expectWithin(f32, ew.atan2With, ref, @floatCast(q[0]), @floatCast(q[1]), 2.13);
    for (r) |q| try lc.expectWithin(f64, ew.atan2With, ref, q[0], q[1], 1.97);
}

test "atan2With .low: zeros, infinities and NaN as atan2" {
    inline for (.{ f32, f64 }) |T| {
        if (comptime !low.available(T)) continue;
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const y = [_]T{ 0, -0.0, 0, -0.0, 1, -1, inf, inf, -inf, 1, nan, 1, 3, -3 };
        const x = [_]T{ 1, 1, -1, -1, 0, -0.0, inf, -inf, 1, inf, 1, nan, -inf, -inf };
        var want: [y.len]T = undefined;
        for (&want, y, x) |*w, p, q| w.* = std.math.atan2(p, q);
        try lc.expectExact(T, ew.atan2With, &y, &x, &want);
    }
}

fn one(comptime T: type) fn (T, T) T {
    return struct {
        fn f(y: T, x: T) T {
            return if (comptime low.available(T)) (low_atan2.Atan2(T){}).one(y, x) else std.math.atan2(y, x);
        }
    }.f;
}

test "atan2With .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.atan2With, one(f32), 4);
    try lc.expectSameBits(f64, ew.atan2With, one(f64), 4);
}

test "atan2With .high, and .low where it is unavailable: atan2 bit for bit" {
    try lc.expectHighIsPlain(ew.atan2, ew.atan2With, &.{ f32, f64 });
}
