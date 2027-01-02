//! `log1pWith`: `.low` within Arm's bounds of an `f128` reference, its
//! special cases exact, each element's bits wherever it falls; `.high` and
//! the types `.low` leaves alone are `log1p` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_log1p = @import("../log1p.zig");
const lc = @import("check.zig");

/// `ln(1 + x)` in `f128`: the series where `1 + x` would round.
fn ref(x: f128) f128 {
    if (@abs(x) < 0x1p-20) return x - x * x * (0.5 - x * (1.0 / 3.0 - x / 4.0));
    return @log(1 + x);
}

test "log1pWith .low: within 1.70 ulp (f32), 2.45 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs; [-inf, -1] in the last sweep's negative half
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 1 }, .{ 1, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.log1pWith, ref, r[0], r[1], 1.70);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0.001 }, .{ 0.001, 1 }, .{ 1, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.log1pWith, ref, r[0], r[1], 2.45);
}

test "log1pWith .low: NaN, infinities, signed zeros, subnormals, -1 and below exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, -nan, inf, -inf, 0, -0.0, tiny, -tiny, -1, -1.5, -std.math.floatMax(T) };
        const want = [_]T{ nan, nan, inf, nan, 0, -0.0, tiny, -tiny, -inf, nan, nan };
        try lc.expectExact(T, ew.log1pWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_log1p.Log1p(T){}).one(x) else std.math.log1p(x);
        }
    }.f;
}

test "log1pWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.log1pWith, one(f32), 4);
    try lc.expectSameBits(f64, ew.log1pWith, one(f64), 4);
}

test "log1pWith .high, and .low where it is unavailable: log1p bit for bit" {
    try lc.expectHighIsPlain(ew.log1p, ew.log1pWith, &.{ f32, f64 });
}
