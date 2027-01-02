//! `sinhWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `sinh` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_sinh = @import("../sinh.zig");
const lc = @import("check.zig");

/// `sinh x` in `f128`: the series where `exp` would cancel.
fn ref(x: f128) f128 {
    if (@abs(x) < 0x1p-20) return x + x * x * x * (1.0 / 6.0 + x * x / 120.0);
    return (@exp(x) - @exp(-x)) / 2;
}

test "sinhWith .low: within 2.26 ulp (f32), 2.53 (f64) of f128 over each range" {
    // the source's TEST_SYM_INTERVALs
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1.6a09e8p-32 }, .{ 0x1.6a09e8p-32, 0x1.61814ap+6 }, .{ 0x1.61814ap+6, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.sinhWith, ref, r[0], r[1], 2.26);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-26 }, .{ 0x1p-26, 0x1p9 }, .{ 0x1p9, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.sinhWith, ref, r[0], r[1], 2.53);
}

test "sinhWith .low: NaN, infinities, signed zeros, subnormals and overflow exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        // past the bounds with a margin the error cannot cross
        const over: T = if (T == f32) 89.5 else 711;
        const x = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, over, -over, big, -big };
        const want = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, inf, -inf, inf, -inf };
        try lc.expectExact(T, ew.sinhWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_sinh.Sinh(T){}).one(x) else std.math.sinh(x);
        }
    }.f;
}

test "sinhWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.sinhWith, one(f32), 100);
    try lc.expectSameBits(f64, ew.sinhWith, one(f64), 800);
}

test "sinhWith .high, and .low where it is unavailable: sinh bit for bit" {
    try lc.expectHighIsPlain(ew.sinh, ew.sinhWith, &.{ f32, f64 });
}
