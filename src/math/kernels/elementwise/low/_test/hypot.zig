//! `hypotWith`: `.low` within Arm's bound of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `hypot` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_hypot = @import("../hypot.zig");
const lc = @import("check2.zig");

/// `√(x² + y²)` in `f128`, where neither square overflows or underflows.
fn ref(x: f128, y: f128) f128 {
    if (std.math.isInf(x) or std.math.isInf(y)) return std.math.inf(f128);
    return @sqrt(x * x + y * y);
}

test "hypotWith .low: within 1.21 ulp of f128 over each range" {
    // the source's TEST_INTERVAL2s: every finite pair, both signs
    try lc.expectWithin(f32, ew.hypotWith, ref, 0, std.math.inf(f32), 1.21);
    try lc.expectWithin(f32, ew.hypotWith, ref, 0x1p-149, 0x1p-60, 1.21);
    try lc.expectWithin(f32, ew.hypotWith, ref, 0x1p60, std.math.floatMax(f32), 1.21);
    try lc.expectWithin(f64, ew.hypotWith, ref, 0, std.math.inf(f64), 1.21);
    try lc.expectWithin(f64, ew.hypotWith, ref, 0x1p-1074, 0x1p-459, 1.21);
    try lc.expectWithin(f64, ew.hypotWith, ref, 0x1p511, std.math.floatMax(f64), 1.21);
}

test "hypotWith .low: NaN, infinities, zeros and subnormals exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const big = std.math.floatMax(T);
        const x = [_]T{ inf, nan, -inf, nan, inf, 0, -0.0, tiny, -tiny, 3, big, big };
        const y = [_]T{ nan, inf, -inf, nan, 2, 0, -0.0, 0, -tiny, -4, 0, big };
        const want = [_]T{ inf, inf, inf, nan, inf, 0, 0, tiny, tiny * std.math.sqrt2, 5, big, inf };
        try lc.expectExact(T, ew.hypotWith, &x, &y, &want);
    }
}

fn one(comptime T: type) fn (T, T) T {
    return struct {
        fn f(x: T, y: T) T {
            return if (comptime low.available(T)) (low_hypot.Hypot(T){}).one(x, y) else std.math.hypot(x, y);
        }
    }.f;
}

test "hypotWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.hypotWith, one(f32), 0x1p70);
    try lc.expectSameBits(f64, ew.hypotWith, one(f64), 0x1p600);
}

test "hypotWith .high, and .low where it is unavailable: hypot bit for bit" {
    try lc.expectHighIsPlain(ew.hypot, ew.hypotWith, &.{ f32, f64 });
}
