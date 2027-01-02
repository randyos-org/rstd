//! `powWith` and `powScalarWith`: `.low` within Arm's bounds of an `f128`
//! reference, its special cases exact, each element's bits wherever it
//! falls; `.high` and the types `.low` leaves alone are `pow` bit for bit.

const std = @import("std");
const rstd = @import("rstd");
const ew = rstd.math.kernels.elementwise;
const check = @import("../../../blas/_test/check.zig");
const low = @import("../util.zig");
const low_pow = @import("../pow.zig");
const lc = @import("check2.zig");

const testing = std.testing;

/// `xʸ` in `f128` by `exp(y log |x|)`, negative for a negative `x` and odd
/// `y`, NaN for a negative `x` and `y` no integer; `f64`'s `pow` where an
/// input is zero, infinite or NaN, or `x` is 1.
fn ref(x: f128, y: f128) f128 {
    const special = x == 0 or y == 0 or x == 1 or !std.math.isFinite(x) or !std.math.isFinite(y);
    if (special) return std.math.pow(f64, @floatCast(x), @floatCast(y));
    if (x > 0) return @exp(y * @log(x));
    if (@trunc(y) != y) return std.math.nan(f128);
    const m = @exp(y * @log(-x));
    return if (@rem(y, 2) != 0) -m else m;
}

test "powWith .low: within 2.58 ulp (f32), 1.05 (f64) of f128 over each range" {
    const inf64 = std.math.floatMax(f64);
    // the source's TEST_INTERVAL2s, every pair of signs, `floatMax` for inf
    const r64 = [_][2][2]f64{
        .{ .{ 0, 0x1p-1022 }, .{ 0, inf64 } },
        .{ .{ 0x1p-1022, inf64 }, .{ 0, inf64 } },
        .{ .{ 0, inf64 }, .{ 0, 0x1p-65 } },
        .{ .{ 0, inf64 }, .{ 0x1p-65, 0x1p63 } },
        .{ .{ 0, inf64 }, .{ 0x1p63, inf64 } },
        .{ .{ 0x1p-1, 0x1p1 }, .{ 0x1p-10, 0x1p10 } },
        .{ .{ 0x1p-500, 0x1p500 }, .{ 0x1p-1, 0x1p1 } },
        .{ .{ 0x1.ep-1, 0x1.1p0 }, .{ 0x1p8, 0x1p16 } },
        .{ .{ 0x1p-300, 0x1p-200 }, .{ 0x1p-20, 0x1p-10 } },
        .{ .{ 0x1p50, 0x1p100 }, .{ 0x1p-20, 0x1p-10 } },
        .{ .{ 0, 10 }, .{ 3, 3 } },
        .{ .{ 0, 10 }, .{ 4, 4 } },
        .{ .{ 0, 10 }, .{ 0, 10 } },
    };
    for (r64) |r| try lc.expectWithinEach(f64, ew.powWith, ref, r[0], r[1], 1.05);
    const inf32 = std.math.floatMax(f32);
    const r32 = [_][2][2]f32{
        .{ .{ 0, 0x1p-126 }, .{ 0, inf32 } },
        .{ .{ 0x1p-126, 1 }, .{ 0, inf32 } },
        .{ .{ 1, inf32 }, .{ 0, inf32 } },
        .{ .{ 0x1p-1, 0x1p1 }, .{ 0x1p-7, 0x1p7 } },
        .{ .{ 0x1p-70, 0x1p70 }, .{ 0x1p-1, 0x1p1 } },
        .{ .{ 0x1.ep-1, 0x1.1p0 }, .{ 0x1p8, 0x1p14 } },
        .{ .{ 0, 10 }, .{ 1, 1 } },
        .{ .{ 0, 10 }, .{ 3, 3 } },
        .{ .{ 0, 10 }, .{ 4, 4 } },
        .{ .{ 0, 10 }, .{ 0, 10 } },
    };
    for (r32) |r| try lc.expectWithinEach(f32, ew.powWith, ref, r[0], r[1], 2.58);
}

test "powWith .low: zeros, infinities, NaN, ±1, overflow and underflow as pow" {
    inline for (.{ f32, f64 }) |T| {
        if (comptime !low.available(T)) continue;
        const inf = std.math.inf(T);
        const nan = std.math.nan(T);
        const tiny = std.math.floatTrueMin(T);
        // past the bounds with a margin the error cannot cross
        const over: T = if (T == f32) 129 else 1025;
        const under: T = if (T == f32) -151 else -1076;
        const x = [_]T{ 0, -0.0, 0, -0.0, 0, -0.0, inf, -inf, -inf, inf, -inf, nan, nan, 1, 1, 1, -1, -1, 0.5, 0.5, 2, 2, 2, 2, -2, -2, -2, -2, tiny, -tiny, 3, -3 };
        const y = [_]T{ 3, 3, -3, -3, 2, -2, 2, 3, -3, -0.5, 0.5, 0, 2, nan, inf, -inf, inf, -inf, inf, -inf, inf, -inf, over, under, over, under, over + 1, under - 1, 0, 0, nan, 0.5 };
        var want: [x.len]T = undefined;
        for (&want, x, y) |*w, p, q| w.* = std.math.pow(T, p, q);
        try lc.expectExact(T, ew.powWith, &x, &y, &want);
    }
}

fn one(comptime T: type) fn (T, T) T {
    return struct {
        fn f(x: T, y: T) T {
            return if (comptime low.available(T)) (low_pow.Pow(T){}).one(x, y) else std.math.pow(T, x, y);
        }
    }.f;
}

test "powWith .low: an element's bits wherever it falls, at any worker count" {
    try lc.expectSameBits(f32, ew.powWith, one(f32), 4);
    try lc.expectSameBits(f64, ew.powWith, one(f64), 30);
}

test "powWith .high, and .low where it is unavailable: pow bit for bit" {
    try lc.expectHighIsPlain(ew.pow, ew.powWith, &.{ f32, f64 });
}

test "powScalarWith: powWith's bits at .low, powScalar's at .high" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const n = 1001;
        const x = try al.alloc(T, n);
        defer al.free(x);
        const y = try al.alloc(T, n);
        defer al.free(y);
        const p = try al.alloc(T, n);
        defer al.free(p);
        const q = try al.alloc(T, n);
        defer al.free(q);
        check.fill(T, x, 21);
        for (x) |*v| v.* = @abs(v.*) * 8;
        x[7] = -2;
        x[9] = 0;
        for ([_]T{ 0, 0.5, -1.5, 2, 3, 37.25, std.math.inf(T) }) |b| {
            @memset(y, b);
            try ew.powWith(check.io, T, .of(x), .of(y), .of(p), .low);
            try ew.powScalarWith(check.io, T, b, .of(x), .of(q), .low);
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(p), std.mem.sliceAsBytes(q));
            try ew.powScalar(check.io, T, b, .of(x), .of(p));
            try ew.powScalarWith(check.io, T, b, .of(x), .of(q), .high);
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(p), std.mem.sliceAsBytes(q));
        }
    }
}
