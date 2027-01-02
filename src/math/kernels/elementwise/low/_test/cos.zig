//! `cosWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `cos` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_cos = @import("../cos.zig");
const lc = @import("check.zig");
const scalar = @import("../../../../scalar.zig");

fn ref(x: f128) f128 {
    return @cos(x);
}

test "cosWith .low: within 2.19 ulp (f32), 3.28 (f64) of f128 over each range" {
    // the source's TEST_SYM_INTERVALs: the fast path, then the reduction
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p20 }, .{ 0x1p20, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.cosWith, ref, r[0], r[1], 2.19);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p23 }, .{ 0x1p23, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.cosWith, ref, r[0], r[1], 3.28);
}

test "cosWith .low: NaN, infinities, signed zeros and subnormals exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny };
        const want = [_]T{ nan, nan, nan, 1, 1, 1, 1 };
        try lc.expectExact(T, ew.cosWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_cos.Cos(T){}).one(x) else scalar.cos(x);
        }
    }.f;
}

test "cosWith .low: an element's bits wherever it falls, at any worker count" {
    // a quarter of the elements past each type's fast range
    try lc.expectSameBits(f32, ew.cosWith, one(f32), 0x1p22);
    try lc.expectSameBits(f64, ew.cosWith, one(f64), 0x1p25);
}

test "cosWith .high, and .low on f16 and where it is unavailable: cos bit for bit" {
    try lc.expectHighIsPlain(ew.cos, ew.cosWith, &.{ f16, f32, f64 });
}
