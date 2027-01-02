//! `medianAbsDeviation` against hand values and a brute-force sort of the
//! deviations, with NaNs and infinities.

const std = @import("std");
const rstd = @import("rstd");
const bitwise = @import("../../blas/_test/bitwise.zig");
const check = @import("../../blas/_test/check.zig");
const stats = rstd.math.kernels.stats;

const testing = std.testing;
const mad = stats.medianAbsDeviation;
const madFrom = @import("../mad.zig").medianAbsDeviationFrom;

test "medianAbsDeviation: hand values" {
    const al = testing.allocator;
    try testing.expectEqual(1, try mad(al, f64, .include, &[_]f64{ 1, 1, 2, 2, 4, 6, 9 }));
    try testing.expectEqual(1, try mad(al, f64, .include, &[_]f64{ 4, 1, 3, 2 }));
    try testing.expectEqual(0.5, try mad(al, f32, .include, &[_]f32{ 2, 1 }));
    try testing.expectEqual(0, try mad(al, f64, .include, &[_]f64{5}));
    try testing.expectEqual(0, try mad(al, f64, .include, &[_]f64{ 3, 3, 3, 1 }));
    try testing.expectError(error.EmptyInput, mad(al, f64, .include, &[_]f64{}));
}

/// The median of the sorted `s`, as the kernel takes it.
fn middle(comptime T: type, s: []const T) T {
    const n = s.len;
    if (n % 2 == 1) return s[n / 2];
    const W = if (T == f32) f64 else T;
    const a: W = s[n / 2 - 1];
    const b: W = s[n / 2];
    return @floatCast(b - (b - a) * 0.5);
}

fn bruteForce(comptime T: type, x: []T) T {
    std.sort.pdq(T, x, {}, std.sort.asc(T));
    const m = middle(T, x);
    for (x) |*v| v.* = @abs(v.* - m);
    std.sort.pdq(T, x, {}, std.sort.asc(T));
    return middle(T, x);
}

test "medianAbsDeviation: a sort of the deviations, ties and all sizes" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const U = if (T == f32) u32 else u64;
        var x: [300]T = undefined;
        var y: [300]T = undefined;
        for (0..4) |seed| {
            if (seed < 2) check.fill(T, &x, seed) else check.fillSeq(T, &x, seed);
            for (1..x.len + 1) |n| {
                @memcpy(y[0..n], x[0..n]);
                const want = bruteForce(T, y[0..n]);
                const got = try mad(al, T, .include, x[0..n]);
                if (@as(U, @bitCast(want)) != @as(U, @bitCast(got))) {
                    std.debug.print("medianAbsDeviation {s} seed {d} n={d}: {d}, want {d}\n", .{ @typeName(T), seed, n, got, want });
                    return error.TestUnexpectedResult;
                }
            }
        }
    }
}

/// Both paths of `medianAbsDeviationFrom` on `x`, bit for bit.
fn expectPathsAgree(comptime T: type, nan: stats.Nan, x: []const T) !void {
    const U = @Int(.unsigned, @bitSizeOf(T));
    const al = testing.allocator;
    const sorted = try madFrom(al, T, nan, x, std.math.maxInt(usize));
    const selected = try madFrom(al, T, nan, x, 0);
    if (@as(U, @bitCast(sorted)) != @as(U, @bitCast(selected))) {
        std.debug.print("medianAbsDeviation {s} n={d}: sort {d}, selection {d}\n", .{ @typeName(T), x.len, sorted, selected });
        return error.TestUnexpectedResult;
    }
}

test "medianAbsDeviation: the sort and the selections give the same bits" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    inline for (.{ f32, f64 }) |T| {
        var x: [600]T = undefined;
        for (0..4) |seed| {
            if (seed < 2) check.fill(T, &x, seed) else check.fillSeq(T, &x, seed);
            for (1..x.len + 1) |n| try expectPathsAgree(T, .include, x[0..n]);
        }
    }
    // signed zeros, ties, infinities and NaNs
    const cases = [_][]const f64{
        &.{ -0.0, 0.0, 0.0 },
        &.{ 0.0, -0.0, -0.0, 0.0 },
        &.{ -0.0, -0.0, 1, 0.0, -1 },
        &.{ 0.0, -0.0, 2, -0.0, 0.0, 3 },
        &.{ -1, 0.0, -0.0 },
        &.{ 0.0, -0.0, 1 },
        &.{ -2, 0.0, 0.0, -0.0, -0.0 },
        &.{ 0.0, 0.0, -0.0, -0.0, 2 },
        &.{ 1, 2, inf },
        &.{ -inf, 1, 2, inf },
        &.{ -inf, -inf, 0, inf },
        &.{ inf, inf, 1 },
        &.{ nan, 1, 1, 2, nan, 2, 4, 6, 9 },
        &.{ nan, nan },
        &.{ nan, -0.0, 0.0, nan, -0.0 },
    };
    for (cases) |c| {
        try expectPathsAgree(f64, .include, c);
        try expectPathsAgree(f64, .omit, c);
    }
}

test "medianAbsDeviation: NaN included or omitted, infinities" {
    const al = testing.allocator;
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const x = [_]f64{ nan, 1, 1, 2, nan, 2, 4, 6, 9 };
    try testing.expect(std.math.isNan(try mad(al, f64, .include, &x)));
    try testing.expectEqual(1, try mad(al, f64, .omit, &x));
    try testing.expect(std.math.isNan(try mad(al, f64, .omit, &[_]f64{ nan, nan })));
    // a finite median: deviations of infinite elements are infinite
    try testing.expectEqual(1, try mad(al, f64, .include, &[_]f64{ 1, 2, inf }));
    try testing.expectEqual(inf, try mad(al, f64, .include, &[_]f64{ -inf, 1, 2, inf }));
    // an infinite median: inf - inf
    try testing.expect(std.math.isNan(try mad(al, f64, .include, &[_]f64{ inf, inf, 1 })));
}
