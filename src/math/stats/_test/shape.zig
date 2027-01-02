//! Tests of `rstd.math.stats`' skewness, kurtosis, the mean and median
//! absolute deviations and `zscore`: SciPy's values, an `f128` reference in every summation mode,
//! and the edge cases.

const std = @import("std");
const rstd = @import("rstd");
const stats = rstd.math.stats;

const testing = std.testing;
const Io = std.Io;

const sample = [_]f64{ 2, 4, 4, 4, 5, 5, 7, 9 };

test "skewness, kurtosis: SciPy's values, both normalizations" {
    const io = testing.io;
    // SciPy's `skew` docstring
    try testing.expectEqual(0, try stats.skewness(io, f64, &[_]f64{ 1, 2, 3, 4, 5 }, .population));
    const doc = [_]f64{ 2, 8, 0, 4, 1, 9, 9, 0 };
    try testing.expectApproxEqRel(0.2650554122698573, try stats.skewness(io, f64, &doc, .population), 1e-15);
    try testing.expectApproxEqRel(0.3305821804079746, try stats.skewness(io, f64, &doc, .sample), 1e-15);
    try testing.expectApproxEqRel(-1.6660010752838508, try stats.kurtosis(io, f64, &doc, .population), 1e-15);
    try testing.expectApproxEqRel(-2.098602258096087, try stats.kurtosis(io, f64, &doc, .sample), 1e-15);
    // m2 = 4, m3 = 21/4, m4 = 89/2
    try testing.expectEqual(0.65625, try stats.skewness(io, f64, &sample, .population));
    try testing.expectApproxEqRel(0.8184875533567996, try stats.skewness(io, f64, &sample, .sample), 1e-15);
    try testing.expectEqual(-0.21875, try stats.kurtosis(io, f64, &sample, .population));
    try testing.expectApproxEqRel(0.940625, try stats.kurtosis(io, f64, &sample, .sample), 1e-15);
    // integers and f16 take the loops here
    const ints = [_]i32{ 1, 2, 3, 4, 10 };
    try testing.expectApproxEqRel(1.1384199576606167, try stats.skewness(io, f64, &ints, .population), 1e-15);
    try testing.expectApproxEqRel(1.6970562748477143, try stats.skewness(io, f64, &ints, .sample), 1e-15);
    try testing.expectApproxEqRel(-0.212, try stats.kurtosis(io, f64, &ints, .population), 1e-14);
    try testing.expectApproxEqRel(3.152, try stats.kurtosis(io, f64, &ints, .sample), 1e-15);
    const h = [_]f16{ 2, 4, 4, 4, 5, 5, 7, 9 };
    try testing.expectEqual(0.65625, try stats.skewness(io, f32, &h, .population));
    try testing.expectEqual(-0.21875, try stats.kurtosis(io, f32, &h, .population));
}

test "skewness, kurtosis: the edge cases" {
    const io = testing.io;
    try testing.expectError(error.EmptyInput, stats.skewness(io, f64, &[_]f64{}, .sample));
    try testing.expectError(error.EmptyInput, stats.kurtosis(io, f32, &[_]f32{}, .sample));
    // all equal, or one element: NaN, as SciPy
    const flat = [_]f64{ 0.1, 0.1, 0.1, 0.1, 0.1 };
    for ([_]stats.Normalize{ .sample, .population }) |nz| {
        try testing.expect(std.math.isNan(try stats.skewness(io, f64, &flat, nz)));
        try testing.expect(std.math.isNan(try stats.kurtosis(io, f64, &flat, nz)));
        try testing.expect(std.math.isNan(try stats.skewness(io, f64, flat[0..1], nz)));
        try testing.expect(std.math.isNan(try stats.kurtosis(io, f64, &[_]f64{ 0, 0 }, nz)));
    }
    // too few to adjust: the biased value, as SciPy
    const three = [_]f64{ 1, 2, 7 };
    try testing.expectEqual(try stats.skewness(io, f64, three[0..2], .population), try stats.skewness(io, f64, three[0..2], .sample));
    try testing.expectEqual(try stats.kurtosis(io, f64, &three, .population), try stats.kurtosis(io, f64, &three, .sample));
    // NaN propagates unless omitted
    const nan = std.math.nan(f64);
    const with_nans = [_]f64{ nan, 2, 4, 4, nan, 4, 5, 5, 7, 9, nan };
    try testing.expect(std.math.isNan(try stats.skewness(io, f64, &with_nans, .sample)));
    try testing.expect(std.math.isNan(try stats.kurtosis(io, f64, &with_nans, .sample)));
    for ([_]stats.Summation{ .plain, .compensated, .fast, .reproducible }) |s| {
        const omit: stats.MomentOptions = .{ .summation = s, .nan = .omit };
        try testing.expectApproxEqRel(0.65625, try stats.skewnessWith(io, f64, &with_nans, .population, omit), 1e-15);
        try testing.expectApproxEqRel(0.940625, try stats.kurtosisWith(io, f64, &with_nans, .sample, omit), 1e-15);
        try testing.expect(std.math.isNan(try stats.skewnessWith(io, f64, &[_]f64{ nan, nan }, .sample, omit)));
    }
}

/// Skewness and excess kurtosis in `f128`, both normalizations.
fn reference(comptime T: type, x: []const T) [4]f128 {
    var sum: f128 = 0;
    for (x) |v| sum += v;
    const n: f128 = @floatFromInt(x.len);
    const m = sum / n;
    var m2: f128 = 0;
    var m3: f128 = 0;
    var m4: f128 = 0;
    for (x) |v| {
        const d = @as(f128, v) - m;
        m2 += d * d;
        m3 += d * d * d;
        m4 += d * d * d * d;
    }
    m2 /= n;
    m3 /= n;
    m4 /= n;
    const g = m3 / (m2 * @sqrt(m2));
    const b = m4 / (m2 * m2);
    return .{ g, @sqrt((n - 1) * n) / (n - 2) * g, b - 3, ((n * n - 1) * b - 3 * (n - 1) * (n - 1)) / ((n - 2) * (n - 3)) };
}

test "skewness, kurtosis: an f128 reference in every mode, the mean's rounding removed" {
    const io = testing.io;
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const x = try al.alloc(T, 5000);
        defer al.free(x);
        var prng: std.Random.DefaultPrng = .init(7);
        const r = prng.random();
        // skewed, and far from 0, so the mean rounds
        for (x) |*v| v.* = @floatCast(1000 + std.math.exp(r.floatNorm(f64)));
        for ([_]usize{ 4, 50, 5000 }) |n| {
            const want = reference(T, x[0..n]);
            for ([_]stats.Summation{ .plain, .compensated, .fast, .reproducible }) |s| {
                const o: stats.MomentOptions = .{ .summation = s };
                const got = [4]T{
                    try stats.skewnessWith(io, T, x[0..n], .population, o),
                    try stats.skewnessWith(io, T, x[0..n], .sample, o),
                    try stats.kurtosisWith(io, T, x[0..n], .population, o),
                    try stats.kurtosisWith(io, T, x[0..n], .sample, o),
                };
                // f32 sums in f64, but `.fast` in f32 lanes
                const tol: f128 = if (T == f64) 1e-9 else if (s == .fast) 1e-2 else 1e-5;
                for (got, want, 0..) |g, w, k| {
                    if (!(@abs(g - w) <= tol * (1 + @abs(w)))) {
                        std.debug.print("{s} {t} n={d} statistic {d}: {d}, want {d}\n", .{ @typeName(T), s, n, k, g, @as(f64, @floatCast(w)) });
                        return error.TestUnexpectedResult;
                    }
                }
            }
        }
    }
}

test "medianAbsDeviation: floats, integers, NaN omitted" {
    const al = testing.allocator;
    try testing.expectEqual(1, try stats.medianAbsDeviation(al, f64, &[_]f64{ 1, 1, 2, 2, 4, 6, 9 }));
    try testing.expectEqual(1, try stats.medianAbsDeviation(al, f32, &[_]i32{ 1, 1, 2, 2, 4, 6, 9 }));
    try testing.expectEqual(2, try stats.medianAbsDeviation(al, f64, &[_]u8{ 1, 2, 5, 9 }));
    try testing.expectError(error.EmptyInput, stats.medianAbsDeviation(al, f64, &[_]i32{}));
    const nan = std.math.nan(f32);
    const x = [_]f32{ nan, 1, 1, 2, 2, nan, 4, 6, 9 };
    try testing.expect(std.math.isNan(try stats.medianAbsDeviation(al, f32, &x)));
    try testing.expectEqual(1, try stats.medianAbsDeviationWith(al, f32, &x, .{ .nan = .omit }));
    // f32 elements as f64
    try testing.expectEqual(1, try stats.medianAbsDeviationWith(al, f64, &x, .{ .nan = .omit }));
}

test "meanAbsDeviation: floats, complex, integers, every mode, NaN omitted" {
    const io = testing.io;
    for ([_]stats.Summation{ .plain, .compensated, .fast, .reproducible }) |s| {
        const o: stats.MomentOptions = .{ .summation = s };
        try testing.expectEqual(1.5, try stats.meanAbsDeviationWith(io, f64, &sample, o));
        try testing.expectEqual(1.5, try stats.meanAbsDeviationWith(io, f32, &[_]f32{ 2, 4, 4, 4, 5, 5, 7, 9 }, o));
        const C = std.math.Complex(f32);
        try testing.expectEqual(2.5, try stats.meanAbsDeviationWith(io, f32, &[_]C{ .init(0, 0), .init(3, 4) }, o));
        const nan = std.math.nan(f64);
        const omit: stats.MomentOptions = .{ .summation = s, .nan = .omit };
        try testing.expectEqual(1.5, try stats.meanAbsDeviationWith(io, f64, &[_]f64{ nan, 2, 4, 4, 4, nan, 5, 5, 7, 9 }, omit));
        try testing.expect(std.math.isNan(try stats.meanAbsDeviationWith(io, f64, &[_]f64{ nan, nan }, omit)));
    }
    try testing.expectEqual(1, try stats.meanAbsDeviation(io, f64, &[_]i32{ 1, 2, 3, 4 }));
    const Cd = std.math.Complex(f64);
    // f16 parts through the loop here
    try testing.expectEqual(2.5, try stats.meanAbsDeviation(io, f64, &[_]std.math.Complex(f16){ .init(0, 0), .init(3, 4) }));
    try testing.expectEqual(2.5, try stats.meanAbsDeviation(io, f64, &[_]Cd{ .init(0, 0), .init(-3, -4) }));
    try testing.expect(std.math.isNan(try stats.meanAbsDeviation(io, f64, &[_]f64{ 1, std.math.nan(f64) })));
    try testing.expectError(error.EmptyInput, stats.meanAbsDeviation(io, f64, &[_]f64{}));
}

test "zscore: SciPy's values, both normalizations, all equal, NaN" {
    const al = testing.allocator;
    const io = testing.io;
    const z = try stats.zscore(al, io, f64, &sample, .population);
    defer al.free(z);
    try testing.expectEqualSlices(f64, &.{ -1.5, -0.5, -0.5, -0.5, 0, 0, 1, 2 }, z);
    // SciPy's `zscore` docstring input; its printout, to four places, has
    // -0.0552 for -0.0554, so these are from Python's `statistics.pstdev`
    const a = [_]f64{ 0.7972, 0.0767, 0.4383, 0.7866, 0.8091, 0.1954, 0.6307, 0.6599, 0.1065, 0.0508 };
    const want = [_]f64{ 1.127246, -1.246996, -0.055426, 1.092316, 1.166459, -0.855847, 0.578583, 0.674805, -1.148797, -1.332343 };
    var out: [10]f64 = undefined;
    try stats.zscoreInto(io, f64, &out, &a, .population);
    for (want, out) |w, g| try testing.expectApproxEqAbs(w, g, 1e-6);
    // its `ddof=1` example's first row
    const b = [_]f32{ 0.3148, 0.0478, 0.6243, 0.4608 };
    var zb: [4]f32 = undefined;
    try stats.zscoreInto(io, f32, &zb, &b, .sample);
    for ([_]f32{ -0.19264823, -1.28415119, 1.07259584, 0.40420358 }, zb) |w, g| try testing.expectApproxEqAbs(w, g, 1e-6);
    // its `nan_policy="omit"` example's first row
    const x = [_]f64{ 25.11, 30.10, std.math.nan(f64), 32.02, 43.15 };
    var zx: [5]f64 = undefined;
    try stats.zscoreIntoWith(io, f64, &zx, &x, .population, .{ .nan = .omit });
    for ([_]f64{ -1.13490897, -0.37830299, 0, -0.08718406, 1.60039602 }, zx, 0..) |w, g, i| {
        if (i == 2) try testing.expect(std.math.isNan(g)) else try testing.expectApproxEqAbs(w, g, 1e-8);
    }
    try stats.zscoreInto(io, f64, &zx, &x, .population);
    for (zx) |g| try testing.expect(std.math.isNan(g));
    // all equal: NaN everywhere
    try stats.zscoreInto(io, f64, zx[0..3], &[_]i32{ 4, 4, 4 }, .sample);
    for (zx[0..3]) |g| try testing.expect(std.math.isNan(g));
    try testing.expectError(error.SliceTooShort, stats.zscoreInto(io, f64, zx[0..2], &[_]i32{ 1, 2, 3 }, .sample));
    try testing.expectError(error.EmptyInput, stats.zscore(al, io, f64, &[_]f64{}, .sample));
}
