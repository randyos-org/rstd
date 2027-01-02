//! `atanhWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `atanh` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_atanh = @import("../atanh.zig");
const lc = @import("check.zig");

/// `atanh x` in `f128`: the series where the logarithm would cancel.
fn ref(x: f128) f128 {
    if (@abs(x) > 1) return std.math.nan(f128);
    if (@abs(x) == 1) return std.math.copysign(std.math.inf(f128), x);
    if (@abs(x) < 0x1p-20) return x + x * x * x * (1.0 / 3.0 + x * x / 5.0);
    return (@log(1 + x) - @log(1 - x)) / 2;
}

test "atanhWith .low: within 2.94 ulp (f32), 3.31 (f64) of f128 over each range" {
    // the source's TEST_SYM_INTERVALs
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-12 }, .{ 0x1p-12, 1 }, .{ 1, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.atanhWith, ref, r[0], r[1], 2.94);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 1 }, .{ 1, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.atanhWith, ref, r[0], r[1], 3.31);
}

test "atanhWith .low: NaN, infinities, signed zeros, subnormals, ±1 and past ±1 exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny, 1, -1, 1.5, -1.5 };
        const want = [_]T{ nan, nan, nan, 0, -0.0, tiny, -tiny, inf, -inf, nan, nan };
        try lc.expectExact(T, ew.atanhWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return (low_atanh.Atanh(T){}).one(x);
        }
    }.f;
}

test "atanhWith .low: an element's bits wherever it falls, at any worker count" {
    // only where `.low` is the port: on x87 `std.math.atanh`'s last bit moves
    // with the call site (#481)
    if (comptime low.available(f32)) try lc.expectSameBits(f32, ew.atanhWith, one(f32), 1.25);
    if (comptime low.available(f64)) try lc.expectSameBits(f64, ew.atanhWith, one(f64), 1.25);
}

test "atanhWith .high, and .low where it is unavailable: atanh bit for bit" {
    try lc.expectHighIsPlain(ew.atanh, ew.atanhWith, &.{ f32, f64 });
}
