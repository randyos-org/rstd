//! `asinWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `asin` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_asin = @import("../asin.zig");
const lc = @import("check.zig");

/// `asin x` in `f128`: `f64`'s, then Newton's steps on `sin y = x`.
fn ref(x: f128) f128 {
    if (@abs(x) > 1) return std.math.nan(f128);
    if (@abs(x) == 1) return std.math.copysign(@as(f128, std.math.pi / 2.0), x);
    var y: f128 = std.math.asin(@as(f64, @floatCast(x)));
    for (0..4) |_| y -= (@sin(y) - x) / @cos(y);
    return y;
}

test "asinWith .low: within 2.41 ulp (f32), 2.70 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs; the negative sweeps cover its last
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-12 }, .{ 0x1p-12, 0.5 }, .{ 0.5, 1 }, .{ 1, 0x1p11 }, .{ 0x1p11, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.asinWith, ref, r[0], r[1], 2.41);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-12 }, .{ 0x1p-12, 0.5 }, .{ 0.5, 1 }, .{ 1, 0x1p11 }, .{ 0x1p11, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.asinWith, ref, r[0], r[1], 2.70);
}

test "asinWith .low: NaN, infinities, signed zeros, subnormals, ±1 and past ±1 exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const half_pi: T = std.math.pi / 2.0;
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny, 1, -1, 1.5, -1.5 };
        const want = [_]T{ nan, nan, nan, 0, -0.0, tiny, -tiny, half_pi, -half_pi, nan, nan };
        try lc.expectExact(T, ew.asinWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_asin.Asin(T){}).one(x) else std.math.asin(x);
        }
    }.f;
}

test "asinWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.asinWith, one(f32), 1.25);
    try lc.expectSameBits(f64, ew.asinWith, one(f64), 1.25);
}

test "asinWith .high, and .low where it is unavailable: asin bit for bit" {
    try lc.expectHighIsPlain(ew.asin, ew.asinWith, &.{ f32, f64 });
}
