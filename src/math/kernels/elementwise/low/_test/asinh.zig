//! `asinhWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `asinh` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_asinh = @import("../asinh.zig");
const lc = @import("check.zig");

/// `asinh x` in `f128`: the series where the logarithm would cancel.
fn ref(x: f128) f128 {
    if (std.math.isNan(x) or std.math.isInf(x)) return x;
    const a = @abs(x);
    const y = if (a < 0x1p-20) a - a * a * a * (1.0 / 6.0 - 3.0 * a * a / 40.0) else @log(a + @sqrt(a * a + 1));
    return std.math.copysign(y, x);
}

test "asinhWith .low: within 2.60 ulp (f32), 2.87 (f64) of f128 over each range" {
    // the source's TEST_SYM_INTERVALs
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 1 }, .{ 1, 0x1p64 }, .{ 0x1p64, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.asinhWith, ref, r[0], r[1], 2.60);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-26 }, .{ 0x1p-26, 1 }, .{ 1, 0x1p511 }, .{ 0x1p511, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.asinhWith, ref, r[0], r[1], 2.87);
}

test "asinhWith .low: NaN, infinities, signed zeros and subnormals exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny };
        const want = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny };
        try lc.expectExact(T, ew.asinhWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_asinh.Asinh(T){}).one(x) else std.math.asinh(x);
        }
    }.f;
}

test "asinhWith .low: an element's bits wherever it falls, at any worker count" {
    // past the special bound and below it; subnormals and zeros below 1
    try lc.expectSameBits(f32, ew.asinhWith, one(f32), 0x1p66);
    try lc.expectSameBits(f64, ew.asinhWith, one(f64), 0x1p513);
}

test "asinhWith .high, and .low where it is unavailable: asinh bit for bit" {
    try lc.expectHighIsPlain(ew.asinh, ew.asinhWith, &.{ f32, f64 });
}
