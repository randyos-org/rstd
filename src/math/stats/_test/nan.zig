//! Tests of `rstd.math.stats`' NaN option: omitting NaNs takes the
//! statistics of the rest, NaN if there is none (#160).

const std = @import("std");
const rstd = @import("rstd");
const stats = rstd.math.stats;

const testing = std.testing;
const Complex = std.math.Complex;

const nan = std.math.nan(f64);
const sample = [_]f64{ 2, 4, 4, 4, 5, 5, 7, 9 };
const with_nans = [_]f64{ nan, 2, 4, 4, nan, 4, 5, 5, 7, 9, nan };
const all_nan = [_]f64{ nan, nan };

test "moments omitting NaNs: those of the rest, in every summation mode" {
    const io = testing.io;
    for ([_]stats.Summation{ .plain, .compensated, .fast, .reproducible }) |s| {
        const omit: stats.MomentOptions = .{ .summation = s, .nan = .omit };
        try testing.expectEqual(5, try stats.meanWith(io, f64, &with_nans, omit));
        try testing.expectEqual(4, try stats.varianceWith(io, f64, &with_nans, .population, omit));
        try testing.expectApproxEqRel(32.0 / 7.0, try stats.varianceWith(io, f64, &with_nans, .sample, omit), 1e-15);
        try testing.expectEqual(2, try stats.stdDevWith(io, f64, &with_nans, .population, omit));
        try testing.expect(std.math.isNan(try stats.meanWith(io, f64, &all_nan, omit)));
        try testing.expect(std.math.isNan(try stats.varianceWith(io, f64, &all_nan, .sample, omit)));
        // one left: a sample variance of 0
        try testing.expectEqual(0, try stats.varianceWith(io, f64, &[_]f64{ nan, 3 }, .sample, omit));
    }
    // the default keeps them
    try testing.expect(std.math.isNan(try stats.mean(io, f64, &with_nans)));
    try testing.expect(std.math.isNan(try stats.varianceWith(io, f64, &with_nans, .sample, .{})));
}

test "moments omitting NaNs: f32, complex, the loops' types, integers" {
    const io = testing.io;
    const omit: stats.MomentOptions = .{ .nan = .omit };
    const f = [_]f32{ 1, std.math.nan(f32), 3 };
    try testing.expectEqual(2, try stats.meanWith(io, f32, &f, omit));
    try testing.expectEqual(1, try stats.varianceWith(io, f32, &f, .population, omit));
    // f16 in, f32 out: the loops here
    const h = [_]f16{ 1, std.math.nan(f16), 3 };
    try testing.expectEqual(2, try stats.meanWith(io, f32, &h, omit));
    try testing.expectEqual(2, try stats.varianceWith(io, f32, &h, .sample, omit));
    // a complex element is NaN where either part is
    const C = Complex(f64);
    const z = [_]C{ .init(1, 1), .init(nan, 0), .init(0, nan), .init(3, 3) };
    const m = try stats.meanWith(io, C, &z, omit);
    try testing.expectEqual(2, m.re);
    try testing.expectEqual(2, m.im);
    try testing.expectEqual(2, try stats.varianceWith(io, f64, &z, .population, omit));
    // integers have no NaN to omit
    try testing.expectEqual(2, try stats.meanWith(io, f64, &[_]i32{ 1, 2, 3 }, omit));
}

test "median and quantiles omitting NaNs" {
    const al = testing.allocator;
    try testing.expectEqual(4.5, try stats.medianWith(al, f64, &with_nans, .{ .nan = .omit }));
    try testing.expect(std.math.isNan(try stats.median(al, f64, &with_nans)));
    try testing.expect(std.math.isNan(try stats.medianWith(al, f64, &all_nan, .{ .nan = .omit })));
    const q = try stats.quantileWith(al, f64, &with_nans, &.{ 0, 0.5, 1 }, .{ .nan = .omit });
    defer al.free(q);
    try testing.expectEqualSlices(f64, &.{ 2, 4.5, 9 }, q);
    var out: [2]f64 = undefined;
    try stats.quantileIntoWith(al, f64, &out, &all_nan, &.{ 0.25, 0.75 }, .{ .nan = .omit });
    try testing.expect(std.math.isNan(out[0]) and std.math.isNan(out[1]));
    // a complex median skips elements NaN in either part
    const C = Complex(f64);
    const z = [_]C{ .init(1, 0), .init(nan, 0), .init(2, 0), .init(0, nan), .init(3, 0) };
    const zm = try stats.medianWith(al, C, &z, .{ .nan = .omit });
    try testing.expectEqual(2, zm.re);
}
