//! `expm1With`: `.low` within Arm's bounds of an `f128` reference, its
//! special cases exact, each element's bits wherever it falls; `.high` and
//! the types `.low` leaves alone are `expm1` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_expm1 = @import("../expm1.zig");
const lc = @import("check.zig");

const testing = std.testing;

/// `eˣ − 1` in `f128`: the series where `exp` would cancel.
fn ref(x: f128) f128 {
    if (@abs(x) < 0x1p-20) return x + x * x * (0.5 + x * (1.0 / 6.0 + x / 24.0));
    return @exp(x) - 1;
}

test "expm1With .low: within 1.63 ulp (f32), 2.06 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs
    const r32 = [_][2]f32{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0x1.4d814bbe4473dp+6 }, .{ 0x1.4d814bbe4473dp+6, 0x1.8p+7 }, .{ 0x1.8p+7, std.math.floatMax(f32) } };
    for (r32) |r| try lc.expectWithin(f32, ew.expm1With, ref, r[0], r[1], 1.63);
    const r64 = [_][2]f64{ .{ 0, 0x1p-51 }, .{ 0x1p-51, 0x1.62b7d369a5aa9p+9 }, .{ 0x1.62b7d369a5aa9p+9, 0x1.4p+10 }, .{ 0x1.4p+10, std.math.floatMax(f64) } };
    for (r64) |r| try lc.expectWithin(f64, ew.expm1With, ref, r[0], r[1], 2.06);
}

test "expm1With .low: NaN, infinities, signed zeros, subnormals, overflow and saturation exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        // past the bounds with a margin the error cannot cross
        const over: [2]T = if (T == f32) .{ 88.73, 89 } else .{ 709.79, 710 };
        const x = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, std.math.floatMin(T), over[0], over[1], 1e30, big, -40, -104.5, -1e30, -big };
        const want = [_]T{ std.math.nan(T), inf, -1, 0, -0.0, tiny, -tiny, std.math.floatMin(T), inf, inf, inf, inf, -1, -1, -1, -1 };
        try lc.expectExact(T, ew.expm1With, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_expm1.Expm1(T){}).one(x) else std.math.expm1(x);
        }
    }.f;
}

test "expm1With .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.expm1With, one(f32), 120);
    try lc.expectSameBits(f64, ew.expm1With, one(f64), 900);
}

test "expm1With .high, and .low where it is unavailable: expm1 bit for bit" {
    try lc.expectHighIsPlain(ew.expm1, ew.expm1With, &.{ f32, f64 });
}
