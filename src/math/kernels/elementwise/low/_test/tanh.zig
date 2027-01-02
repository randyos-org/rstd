//! `tanhWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `tanh` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_tanh = @import("../tanh.zig");
const lc = @import("check.zig");

/// `tanh x` in `f128`: the series where `exp` would cancel, `±1` where it overflows.
fn ref(x: f128) f128 {
    if (@abs(x) < 0x1p-20) return x - x * x * x * (1.0 / 3.0 - x * x * 2.0 / 15.0);
    if (@abs(x) > 64) return if (x > 0) 1 else -1;
    const q = @exp(2 * x) - 1;
    return q / (q + 2);
}

test "tanhWith .low: within 2.59 ulp (f32), 2.71 (f64) of f128 over each range" {
    // the source's TEST_SYM_INTERVALs
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-23 }, .{ 0x1p-23, 0x1.205966p+3 }, .{ 0x1.205966p+3, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.tanhWith, ref, r[0], r[1], 2.59);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-27 }, .{ 0x1p-27, 0x1.241bf835f9d5fp+4 }, .{ 0x1.241bf835f9d5fp+4, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.tanhWith, ref, r[0], r[1], 2.71);
}

test "tanhWith .low: NaN, infinities, signed zeros, subnormals and saturation exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        // past the bounds with a margin the error cannot cross
        const over: T = if (T == f32) 9.5 else 19.5;
        const x = [_]T{ std.math.nan(T), inf, -inf, 0, -0.0, tiny, -tiny, over, -over, big, -big };
        const want = [_]T{ std.math.nan(T), 1, -1, 0, -0.0, tiny, -tiny, 1, -1, 1, -1 };
        try lc.expectExact(T, ew.tanhWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_tanh.Tanh(T){}).one(x) else std.math.tanh(x);
        }
    }.f;
}

test "tanhWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.tanhWith, one(f32), 12);
    try lc.expectSameBits(f64, ew.tanhWith, one(f64), 25);
}

test "tanhWith .high, and .low where it is unavailable: tanh bit for bit" {
    try lc.expectHighIsPlain(ew.tanh, ew.tanhWith, &.{ f32, f64 });
}
