//! `atanWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `atan` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_atan = @import("../atan.zig");
const lc = @import("check.zig");

/// `atan x` in `f128`: `f64`'s, then Newton's steps on `sin y = x cos y`.
fn ref(x: f128) f128 {
    if (std.math.isInf(x)) return std.math.copysign(@as(f128, std.math.pi / 2.0), x);
    var y: f128 = std.math.atan(@as(f64, @floatCast(x)));
    for (0..3) |_| y -= (@sin(y) - x * @cos(y)) / (@cos(y) + x * @sin(y));
    return y;
}

test "atanWith .low: within 2.12 ulp (f32), 2.45 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs, both signs
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-30 }, .{ 0x1p-30, 1 }, .{ 1, 0x1p30 }, .{ 0x1p30, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.atanWith, ref, r[0], r[1], 2.12);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-30 }, .{ 0x1p-30, 1 }, .{ 1, 0x1p53 }, .{ 0x1p53, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.atanWith, ref, r[0], r[1], 2.45);
}

test "atanWith .low: NaN, infinities, signed zeros and subnormals exact" {
    inline for (.{ f32, f64 }) |T| {
        // musl's `atanf` gives a rounding below `pi/2` past 2^26, so only where `.low` runs
        if (comptime !low.available(T)) continue;
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const half_pi: T = std.math.pi / 2.0;
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny, std.math.floatMax(T), -std.math.floatMax(T) };
        const want = [_]T{ nan, half_pi, -half_pi, 0, -0.0, tiny, -tiny, half_pi, -half_pi };
        try lc.expectExact(T, ew.atanWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_atan.Atan(T){}).one(x) else std.math.atan(x);
        }
    }.f;
}

test "atanWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.atanWith, one(f32), 4);
    try lc.expectSameBits(f64, ew.atanWith, one(f64), 4);
}

test "atanWith .high, and .low where it is unavailable: atan bit for bit" {
    try lc.expectHighIsPlain(ew.atan, ew.atanWith, &.{ f32, f64 });
}
