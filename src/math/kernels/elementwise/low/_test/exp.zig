//! `expWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `exp` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_exp = @import("../exp.zig");
const lc = @import("check.zig");

const testing = std.testing;

fn ref(x: f128) f128 {
    return @exp(x);
}

test "expWith .low: within 1.99 ulp (f32), 2.4 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs
    const r32 = [_][2]f32{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0x1.5ebb83cf2cf96p+6 }, .{ 0x1.5ebb83cf2cf96p+6, 0x1.8p+7 }, .{ 0x1.8p+7, std.math.floatMax(f32) } };
    for (r32) |r| try lc.expectWithin(f32, ew.expWith, ref, r[0], r[1], 1.99);
    const r64 = [_][2]f64{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0x1.6232bdd76683cp+9 }, .{ 0x1.6232bdd76683cp+9, 163840.0 }, .{ 0x1.6232bdd76683cp+9, std.math.floatMax(f64) } };
    for (r64) |r| try lc.expectWithin(f64, ew.expWith, ref, r[0], r[1], 2.4);
}

test "expWith .low: NaN, infinities, zeros, subnormals, overflow and underflow exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        // past the bounds with a margin the error cannot cross
        const over: [2]T = if (T == f32) .{ 88.73, 89 } else .{ 709.79, 710 };
        const under: [2]T = if (T == f32) .{ -104.5, -105 } else .{ -745.5, -746 };
        const x = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, std.math.floatMin(T), over[0], over[1], 1e30, big, under[0], under[1], -1e30, -big };
        const want = [_]T{ std.math.nan(T), inf, 0, 1, 1, 1, 1, 1, inf, inf, inf, inf, 0, 0, 0, 0 };
        try lc.expectExact(T, ew.expWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_exp.Exp(T){}).one(x) else @exp(x);
        }
    }.f;
}

test "expWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.expWith, one(f32), 120);
    try lc.expectSameBits(f64, ew.expWith, one(f64), 900);
}

test "expWith .high, and .low on f16, complex and where it is unavailable: exp bit for bit" {
    try lc.expectHighIsPlain(ew.exp, ew.expWith, &.{ f16, f32, f64, types.Complex64 });
}
