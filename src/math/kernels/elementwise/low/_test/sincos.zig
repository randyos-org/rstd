//! `sincosWith`: each output of `.low` within Arm's bounds of an `f128`
//! reference, its special cases exact, each element's bits wherever it
//! falls, in place on either output; `.high` and the types `.low` leaves
//! alone are `sincos` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../../blas/_test/check.zig");
const low = @import("../util.zig");
const low_sincos = @import("../sincos.zig");
const lc = @import("check.zig");

const testing = std.testing;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;
const Accuracy = ew.Accuracy;

/// One output of `sincosWith` (`which` 0 for `sin`, 1 for `cos`) or, with
/// no `acc`, of `sincos`, as a `*With` form with one output; the other
/// goes to scratch.
fn Half(comptime which: u1) type {
    return struct {
        fn with(io: std.Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) !void {
            const other = try testing.allocator.alloc(T, x.n);
            defer testing.allocator.free(other);
            if (which == 0) try ew.sincosWith(io, T, x, y, .of(other), acc) else try ew.sincosWith(io, T, x, .of(other), y, acc);
        }

        fn plain(io: std.Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) !void {
            const other = try testing.allocator.alloc(T, x.n);
            defer testing.allocator.free(other);
            if (which == 0) try ew.sincos(io, T, x, y, .of(other)) else try ew.sincos(io, T, x, .of(other), y);
        }

        fn one(comptime T: type) fn (T) T {
            return struct {
                fn f(v: T) T {
                    // the plain kernel itself: its `@sin` and `@cos` are kept apart (`map.sinCos`)
                    if (comptime !low.available(T)) {
                        const x = [1]T{v};
                        var y: [2]T = undefined;
                        ew.sincos(check.io, T, .of(&x), .of(y[0..1]), .of(y[1..2])) catch unreachable;
                        return y[which];
                    }
                    return (low_sincos.SinCos(T){}).one(v)[which];
                }
            }.f;
        }
    };
}

fn sinRef(x: f128) f128 {
    return @sin(x);
}

fn cosRef(x: f128) f128 {
    return @cos(x);
}

test "sincosWith .low: sin within 1.92 ulp, cos 1.93 (f32); sin 3.18, cos 3.19 (f64)" {
    // the source's TEST_INTERVALs: tiny, the fast path, then the reduction
    const r32 = [_][2]f32{ .{ 0, 0x1p-31 }, .{ 0x1p-31, 0x1p20 }, .{ 0x1p20, std.math.inf(f32) } };
    for (r32) |r| {
        try lc.expectWithin(f32, Half(0).with, sinRef, r[0], r[1], 1.92);
        try lc.expectWithin(f32, Half(1).with, cosRef, r[0], r[1], 1.93);
    }
    const r64 = [_][2]f64{ .{ 0, 0x1p-31 }, .{ 0x1p-31, 0x1p23 }, .{ 0x1p23, std.math.inf(f64) } };
    for (r64) |r| {
        try lc.expectWithin(f64, Half(0).with, sinRef, r[0], r[1], 3.18);
        try lc.expectWithin(f64, Half(1).with, cosRef, r[0], r[1], 3.19);
    }
}

test "sincosWith .low: NaN, infinities, signed zeros and subnormals exact" {
    inline for (.{ f32, f64 }) |T| {
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        const x = [_]T{ nan, inf, -inf, 0, -0.0, tiny, -tiny };
        try lc.expectExact(T, Half(0).with, &x, &.{ nan, nan, nan, 0, -0.0, tiny, -tiny });
        try lc.expectExact(T, Half(1).with, &x, &.{ nan, nan, nan, 1, 1, 1, 1 });
    }
}

test "sincosWith .low: each output's bits wherever it falls, at any worker count" {
    // a quarter of the elements past each type's fast range
    try lc.expectSameBits(f32, Half(0).with, Half(0).one(f32), 0x1p22);
    try lc.expectSameBits(f32, Half(1).with, Half(1).one(f32), 0x1p22);
    try lc.expectSameBits(f64, Half(0).with, Half(0).one(f64), 0x1p25);
    try lc.expectSameBits(f64, Half(1).with, Half(1).one(f64), 0x1p25);
}

test "sincosWith .low: in place on either output" {
    inline for (.{ f32, f64 }) |T| {
        const n = 1003;
        var x: [n]T = undefined;
        check.fill(T, &x, 13);
        for (&x) |*v| v.* *= if (T == f64) 0x1p25 else 0x1p22;
        var s: [n]T = undefined;
        var c: [n]T = undefined;
        try ew.sincosWith(check.io, T, .of(&x), .of(&s), .of(&c), .low);
        var a = x;
        var b: [n]T = undefined;
        try ew.sincosWith(check.io, T, .of(&a), .of(&a), .of(&b), .low);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&s), std.mem.sliceAsBytes(&a));
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&c), std.mem.sliceAsBytes(&b));
        a = x;
        try ew.sincosWith(check.io, T, .of(&a), .of(&b), .of(&a), .low);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&s), std.mem.sliceAsBytes(&b));
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&c), std.mem.sliceAsBytes(&a));
    }
}

test "sincosWith .high, and .low on f16 and where it is unavailable: sincos bit for bit" {
    try lc.expectHighIsPlain(Half(0).plain, Half(0).with, &.{ f16, f32, f64 });
    try lc.expectHighIsPlain(Half(1).plain, Half(1).with, &.{ f16, f32, f64 });
}
