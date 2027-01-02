//! `acoshWith`: `.low` within Arm's bounds of an `f128` reference, its special
//! cases exact, each element's bits wherever it falls; `.high` and the types
//! `.low` leaves alone are `acosh` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const low = @import("../util.zig");
const low_acosh = @import("../acosh.zig");
const lc = @import("check.zig");

/// `acosh x` in `f128`; NaN below 1.
fn ref(x: f128) f128 {
    if (!(x >= 1)) return std.math.nan(f128);
    if (std.math.isInf(x)) return x;
    const m = x - 1;
    return @log(x + @sqrt(m * (x + 1)));
}

test "acoshWith .low: within 3.22 ulp (f32), 3.03 (f64) of f128 over each range" {
    // the source's TEST_INTERVALs; the sweep's negative side is NaN
    const inf32 = std.math.inf(f32);
    const r32 = [_][2]f32{ .{ 0, 1 }, .{ 1, 0x1p64 }, .{ 0x1p64, inf32 } };
    for (r32) |r| try lc.expectWithin(f32, ew.acoshWith, ref, r[0], r[1], 3.22);
    const inf64 = std.math.inf(f64);
    const r64 = [_][2]f64{ .{ 0, 1 }, .{ 1, 0x1p511 }, .{ 0x1p511, inf64 } };
    for (r64) |r| try lc.expectWithin(f64, ew.acoshWith, ref, r[0], r[1], 3.03);
}

test "acoshWith .low: NaN, infinities, zeros, 1 and below 1 exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, 0.5, -1, 1 };
        const want = [_]T{ nan, inf, nan, nan, nan, nan, nan, nan, 0 };
        try lc.expectExact(T, ew.acoshWith, &x, &want);
    }
}

fn one(comptime T: type) fn (T) T {
    return struct {
        fn f(x: T) T {
            return if (comptime low.available(T)) (low_acosh.Acosh(T){}).one(x) else std.math.acosh(x);
        }
    }.f;
}

test "acoshWith .low: an element's bits wherever it falls, at any worker count" {
    // past the special bound and below it, and below 1
    try lc.expectSameBits(f32, ew.acoshWith, one(f32), 0x1p66);
    try lc.expectSameBits(f64, ew.acoshWith, one(f64), 0x1p513);
}

test "acoshWith .high, and .low where it is unavailable: acosh bit for bit" {
    try lc.expectHighIsPlain(ew.acosh, ew.acoshWith, &.{ f32, f64 });
}
