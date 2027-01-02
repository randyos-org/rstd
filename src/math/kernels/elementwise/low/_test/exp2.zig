//! `exp2With`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `exp2` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_exp2 = @import("../exp2.zig");
const lc = @import("check.zig");

fn ref(x: f128) f128 {
    return @exp2(x);
}

test "exp2With .low: within 1.99 ulp (f32), 1.65 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs
    const r32 = [_][2]f32{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0x1.fap+6 }, .{ 0x1.fap+6, 0x1.8p+7 }, .{ 0x1.8p+7, std.math.floatMax(f32) } };
    for (r32) |r| try lc.expectWithin(f32, ew.exp2With, ref, r[0], r[1], 1.99);
    const r64 = [_][2]f64{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0x1.ffp+9 }, .{ 0x1.ffp+9, 0x1.4p+10 }, .{ 0x1.ffp+9, std.math.floatMax(f64) } };
    for (r64) |r| try lc.expectWithin(f64, ew.exp2With, ref, r[0], r[1], 1.65);
}

test "exp2With .low: NaN, infinities, zeros, subnormals, overflow and underflow exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        // past the bounds with a margin the error cannot cross
        const over: [2]T = if (T == f32) .{ 128, 129 } else .{ 1024, 1025 };
        const under: [2]T = if (T == f32) .{ -151, -152 } else .{ -1076, -1077 };
        const x = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, std.math.floatMin(T), over[0], over[1], 1e30, big, under[0], under[1], -1e30, -big };
        const want = [_]T{ std.math.nan(T), inf, 0, 1, 1, 1, 1, 1, inf, inf, inf, inf, 0, 0, 0, 0 };
        try lc.expectExact(T, ew.exp2With, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_exp2.Exp2(T){}).one(x) else @exp2(x);
        }
    }.f;
}

test "exp2With .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.exp2With, one(f32), 200);
    try lc.expectSameBits(f64, ew.exp2With, one(f64), 1300);
}

test "exp2With .high, and .low on f16 and where it is unavailable: exp2 bit for bit" {
    try lc.expectHighIsPlain(ew.exp2, ew.exp2With, &.{ f16, f32, f64 });
}
