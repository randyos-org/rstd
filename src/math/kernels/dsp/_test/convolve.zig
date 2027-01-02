//! `convolve` and `correlate` against NumPy's docstring values and an
//! `f128` direct sum.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../blas/_test/check.zig");
const dsp = rstd.math.kernels.dsp;

const testing = std.testing;
const Complex = std.math.Complex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;
const Mode = dsp.ConvolutionMode;

fn run(comptime corr: bool, mode: Mode, x: []const f64, h: []const f64, out: []f64) ![]f64 {
    const y = out[0..dsp.convolutionLength(mode, x.len, h.len)];
    if (corr) try dsp.correlate(check.io, f64, mode, .of(x), .of(h), .of(y)) else try dsp.convolve(check.io, f64, mode, .of(x), .of(h), .of(y));
    return y;
}

test "convolve, correlate: NumPy's docstring values" {
    var out: [8]f64 = undefined;
    const a = [_]f64{ 1, 2, 3 };
    const v = [_]f64{ 0, 1, 0.5 };
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2.5, 4, 1.5 }, try run(false, .full, &a, &v, &out));
    try testing.expectEqualSlices(f64, &.{ 1, 2.5, 4 }, try run(false, .same, &a, &v, &out));
    try testing.expectEqualSlices(f64, &.{2.5}, try run(false, .valid, &a, &v, &out));
    try testing.expectEqualSlices(f64, &.{3.5}, try run(true, .valid, &a, &v, &out));
    try testing.expectEqualSlices(f64, &.{ 2, 3.5, 3 }, try run(true, .same, &a, &v, &out));
    try testing.expectEqualSlices(f64, &.{ 0.5, 2, 3.5, 3, 0 }, try run(true, .full, &a, &v, &out));
    const C = Complex(f64);
    const za = [_]C{ .init(1, 1), .init(2, 0), .init(3, -1) };
    const zv = [_]C{ .init(0, 0), .init(1, 0), .init(0, 0.5) };
    var z: [5]C = undefined;
    try dsp.correlate(check.io, C, .full, .of(&za), .of(&zv), .of(&z));
    const want = [_]C{ .init(0.5, -0.5), .init(1, 0), .init(1.5, -1.5), .init(3, -1), .init(0, 0) };
    for (want, z) |w, g| try testing.expect(w.re == g.re and w.im == g.im);
    // swapped: the reverse, conjugated
    try dsp.correlate(check.io, C, .full, .of(&zv), .of(&za), .of(&z));
    const back = [_]C{ .init(0, 0), .init(3, 1), .init(1.5, 1.5), .init(1, 0), .init(0.5, 0.5) };
    for (back, z) |w, g| try testing.expect(w.re == g.re and w.im == g.im);
}

/// Point `k` of the full convolution (`corr`: correlation) in `f128`.
fn full(comptime corr: bool, x: []const f64, h: []const f64, k: usize) f128 {
    var s: f128 = 0;
    const m = h.len;
    for (x, 0..) |xv, j| {
        if (j > k or k - j >= m) continue;
        const g = if (corr) h[m - 1 - (k - j)] else h[k - j];
        s += @as(f128, xv) * g;
    }
    return s;
}

test "convolve, correlate: an f128 direct sum, either operand longer, any stride" {
    var bx: [3 * 40]f64 = undefined;
    var bh: [3 * 40]f64 = undefined;
    var by: [3 * 80]f64 = undefined;
    check.fill(f64, &bx, 41);
    check.fill(f64, &bh, 42);
    for ([_]usize{ 1, 2, 5, 8, 13, 40 }) |n| for ([_]usize{ 1, 2, 3, 4, 9, 40 }) |m| for ([_]Mode{ .full, .same, .valid }) |mode| for ([_][3]isize{ .{ 1, 1, 1 }, .{ 2, -3, 3 } }) |s| {
        const x = try ConstStrided(f64).init(bx[0 .. (n - 1) * @abs(s[0]) + 1], n, s[0]);
        const h = try ConstStrided(f64).init(bh[0 .. (m - 1) * @abs(s[1]) + 1], m, s[1]);
        const len = dsp.convolutionLength(mode, n, m);
        const y = try Strided(f64).init(by[0 .. (len - 1) * @abs(s[2]) + 1], len, s[2]);
        var xs: [40]f64 = undefined;
        var hs: [40]f64 = undefined;
        for (0..n) |i| xs[i] = x.get(i);
        for (0..m) |i| hs[i] = h.get(i);
        const short = @min(n, m);
        inline for (.{ false, true }) |corr| {
            if (corr) try dsp.correlate(check.io, f64, mode, x, h, y) else try dsp.convolve(check.io, f64, mode, x, h, y);
            const off: usize = switch (mode) {
                .full => 0,
                .same => if (corr and n < m) short / 2 else (short - 1) / 2,
                .valid => short - 1,
            };
            for (0..len) |k| try testing.expectApproxEqAbs(@as(f64, @floatCast(full(corr, xs[0..n], hs[0..m], off + k))), y.get(k), 1e-13);
        }
    };
}

test "convolve: empty operands and a wrong output length" {
    var y: [4]f64 = undefined;
    const a = [_]f64{ 1, 2 };
    try testing.expectError(error.EmptyInput, dsp.convolve(check.io, f64, .full, .of(a[0..0]), .of(&a), .of(y[0..0])));
    try testing.expectError(error.LengthMismatch, dsp.convolve(check.io, f64, .full, .of(&a), .of(&a), .of(&y)));
    try testing.expectError(error.LengthMismatch, dsp.correlate(check.io, f64, .valid, .of(&a), .of(&a), .of(y[0..2])));
}
