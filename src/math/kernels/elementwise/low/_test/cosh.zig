//! `coshWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `cosh` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_cosh = @import("../cosh.zig");
const lc = @import("check.zig");

fn ref(x: f128) f128 {
    return (@exp(x) + @exp(-x)) / 2;
}

test "coshWith .low: within 2.39 ulp (f32), 2.63 (f64) of f128 over each range" {
    // the source's TEST_SYM_INTERVALs
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-63 }, .{ 0x1p-63, 1 }, .{ 1, 0x1.5a92d8p+6 }, .{ 0x1.5a92d8p+6, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.coshWith, ref, r[0], r[1], 2.39);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1.628b76e3a7b61p+9 }, .{ 0x1.628b76e3a7b61p+9, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.coshWith, ref, r[0], r[1], 2.63);
}

test "coshWith .low: NaN, infinities, zeros, subnormals and overflow exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        // past the bounds with a margin the error cannot cross
        const over: T = if (T == f32) 89.5 else 711;
        const x = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, over, -over, big, -big };
        const want = [_]T{ std.math.nan(T), inf, inf, 1, 1, 1, 1, inf, inf, inf, inf };
        try lc.expectExact(T, ew.coshWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_cosh.Cosh(T){}).one(x) else std.math.cosh(x);
        }
    }.f;
}

test "coshWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.coshWith, one(f32), 100);
    try lc.expectSameBits(f64, ew.coshWith, one(f64), 800);
}

test "coshWith .high, and .low where it is unavailable: cosh bit for bit" {
    try lc.expectHighIsPlain(ew.cosh, ew.coshWith, &.{ f32, f64 });
}
