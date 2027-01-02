//! Running sums, polynomials and linear interpolation against hand values
//! and their formulas.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../blas/_test/check.zig");
const dsp = rstd.math.kernels.dsp;

const testing = std.testing;
const Complex = std.math.Complex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

test "cumulativeSum: in order, real and complex, in place" {
    var x = [_]f64{ 1, 2, 3, 4 };
    var y: [4]f64 = undefined;
    try dsp.cumulativeSum(f64, &x, &y);
    try testing.expectEqualSlices(f64, &.{ 1, 3, 6, 10 }, &y);
    try dsp.cumulativeSum(f64, &x, &x);
    try testing.expectEqualSlices(f64, &.{ 1, 3, 6, 10 }, &x);
    // in order: (1e16 + 1) - 1e16 is 0, not 1
    var h = [_]f64{ 1e16, 1, -1e16 };
    try dsp.cumulativeSum(f64, &h, &h);
    try testing.expectEqual(0, h[2]);
    var z = [_]Complex(f32){ .init(1, 1), .init(2, -1) };
    try dsp.cumulativeSum(Complex(f32), &z, &z);
    try testing.expect(z[1].re == 3 and z[1].im == 0);
    try testing.expectError(error.LengthMismatch, dsp.cumulativeSum(f64, &x, y[0..3]));
    try dsp.cumulativeSum(f64, x[0..0], y[0..0]);
}

test "evaluatePolynomial: Horner's bits at any stride; no coefficients, an infinity" {
    const al = testing.allocator;
    const coeffs = [_]f64{ 0.5, -1.25, 2, 0.75, -3 };
    const bx = try al.alloc(f64, 3 * 1001);
    defer al.free(bx);
    const by = try al.alloc(f64, 3 * 1001);
    defer al.free(by);
    check.fill(f64, bx, 14);
    for ([_]usize{ 0, 1, 7, 16, 17, 1001 }) |n| for ([_][2]isize{ .{ 1, 1 }, .{ 2, -1 } }) |s| {
        const x = try ConstStrided(f64).init(bx[0..span(n, s[0])], n, s[0]);
        const y = try Strided(f64).init(by[0..span(n, s[1])], n, s[1]);
        try dsp.evaluatePolynomial(check.io, f64, &coeffs, x, y);
        for (0..n) |i| {
            const v = x.get(i);
            var r: f64 = coeffs[0];
            for (coeffs[1..]) |c| r = r * v + c;
            try testing.expectEqual(@as(u64, @bitCast(r)), @as(u64, @bitCast(y.get(i))));
        }
    };
    const inf = std.math.inf(f64);
    const t = [_]f64{ 2, inf, -inf };
    var u: [3]f64 = undefined;
    // x² - 3
    try dsp.evaluatePolynomial(check.io, f64, &.{ 1, 0, -3 }, .of(&t), .of(&u));
    try testing.expectEqualSlices(f64, &.{ 1, inf, inf }, &u);
    try dsp.evaluatePolynomial(check.io, f64, &.{}, .of(&t), .of(&u));
    try testing.expectEqualSlices(f64, &.{ 0, 0, 0 }, &u);
}

fn span(n: usize, stride: isize) usize {
    return if (n == 0) 0 else (n - 1) * @abs(stride) + 1;
}

test "interpolateLinear: NumPy's values, ends held, nodes exact, NaN" {
    const xp = [_]f64{ 1, 2, 3 };
    const fp = [_]f64{ 3, 2, 0 };
    // NumPy's `interp` docstring: interp([0, 1, 1.5, 2.72, 3.14], xp, fp)
    const x = [_]f64{ 0, 1, 1.5, 2.72, 3.14, 2, 3, std.math.nan(f64) };
    var y: [8]f64 = undefined;
    try dsp.interpolateLinear(check.io, f64, &xp, &fp, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ 3, 3, 2.5 }, y[0..3]);
    try testing.expectApproxEqAbs(0.56, y[3], 1e-15);
    try testing.expectEqualSlices(f64, &.{ 0, 2, 0 }, y[4..7]);
    try testing.expect(std.math.isNan(y[7]));
    // one point: everything is it
    try dsp.interpolateLinear(check.io, f64, &.{5}, &.{7}, .of(&x), .of(&y));
    for (y[0..7]) |v| try testing.expectEqual(7, v);
    // a vertical step: NumPy's fallback keeps it finite
    const step = [_]f64{ 0.5, 1, 1.5 };
    try dsp.interpolateLinear(check.io, f64, &.{ 0, 1, 1, 2 }, &.{ 0, 0, 1, 1 }, .of(&step), .of(y[0..3]));
    try testing.expect(std.math.isFinite(y[1]));
    try testing.expectError(error.EmptyInput, dsp.interpolateLinear(check.io, f64, &.{}, &.{}, .of(&x), .of(&y)));
    try testing.expectError(error.LengthMismatch, dsp.interpolateLinear(check.io, f64, &xp, fp[0..2], .of(&x), .of(&y)));
}
