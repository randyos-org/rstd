//! `log10With`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `log10` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_log10 = @import("../log10.zig");
const lc = @import("check.zig");

fn ref(x: f128) f128 {
    return @log10(x);
}

test "log10With .low: within 3.31 ulp (f32), 2.47 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs; the negative sweeps check NaN
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, inf32 }, .{ 0, 0x1p-128 }, .{ 0, 100 }, .{ 0x1p126, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.log10With, ref, r[0], r[1], 3.31);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, inf64 }, .{ 0, 0x1p-1022 }, .{ 0, 100 }, .{ 0x1p-1022, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.log10With, ref, r[0], r[1], 2.47);
}

test "log10With .low: NaN, infinities, zeros, 1 and negatives exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, inf, -inf, 0, -0.0, 1, -1, -tiny, -std.math.floatMax(T) };
        const want = [_]T{ nan, inf, nan, -inf, -inf, 0, nan, nan, nan };
        try lc.expectExact(T, ew.log10With, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_log10.Log10(T){}).one(x) else @log10(x);
        }
    }.f;
}

test "log10With .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.log10With, one(f32), 0x1p100);
    try lc.expectSameBits(f64, ew.log10With, one(f64), 0x1p1000);
}

test "log10With .high, and .low on f16 and where it is unavailable: log10 bit for bit" {
    try lc.expectHighIsPlain(ew.log10, ew.log10With, &.{ f16, f32, f64 });
}
