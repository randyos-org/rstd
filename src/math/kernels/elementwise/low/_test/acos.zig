//! `acosWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `acos` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_acos = @import("../acos.zig");
const lc = @import("check.zig");

/// `acos x` in `f128`: `f64`'s, then Newton's steps on `cos y = x`.
fn ref(x: f128) f128 {
    if (@abs(x) > 1) return std.math.nan(f128);
    if (x == 1) return 0;
    if (x == -1) return std.math.pi;
    var y: f128 = std.math.acos(@as(f64, @floatCast(x)));
    for (0..4) |_| y += (@cos(y) - x) / @sin(y);
    return y;
}

test "acosWith .low: within 1.32 ulp (f32), 1.50 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs; the negative sweeps cover its last
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 0x1p-26 }, .{ 0x1p-26, 0.5 }, .{ 0.5, 1 }, .{ 1, 0x1p11 }, .{ 0x1p11, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.acosWith, ref, r[0], r[1], 1.32);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 0x1p-53 }, .{ 0x1p-53, 0.5 }, .{ 0.5, 1 }, .{ 1, 0x1p11 }, .{ 0x1p11, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.acosWith, ref, r[0], r[1], 1.50);
}

test "acosWith .low: NaN, infinities, zeros, ±1 and past ±1 exact" {
    inline for (.{ f32, f64 }) |T| {
        // musl's `acosf(0)` is a rounding below `pi/2`, so only where `.low` runs
        if (comptime !low.available(T)) continue;
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const half_pi: T = std.math.pi / 2.0;
        const pi: T = std.math.pi;
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny, 1, -1, 1.5, -1.5 };
        const want = [_]T{ nan, nan, nan, half_pi, half_pi, half_pi, half_pi, 0, pi, nan, nan };
        try lc.expectExact(T, ew.acosWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_acos.Acos(T){}).one(x) else std.math.acos(x);
        }
    }.f;
}

test "acosWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.acosWith, one(f32), 1.25);
    try lc.expectSameBits(f64, ew.acosWith, one(f64), 1.25);
}

test "acosWith .high, and .low where it is unavailable: acos bit for bit" {
    try lc.expectHighIsPlain(ew.acos, ew.acosWith, &.{ f32, f64 });
}
