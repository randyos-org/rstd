//! `biquad` and `decimate` against hand values and direct sums.

const std = @import("std");
const rstd = @import("rstd");
const bitwise = @import("../../blas/_test/bitwise.zig");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../blas/_test/check.zig");
const dsp = rstd.math.kernels.dsp;

const testing = std.testing;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

test "biquad: impulse and step responses, cascades, state across calls, in place" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const S = dsp.BiquadSection(f64);
    // y[n] = x[n] + 0.5 y[n - 1]: impulse response 0.5^n
    const pole = [_]S{.{ .b0 = 1, .b1 = 0, .b2 = 0, .a1 = -0.5, .a2 = 0 }};
    var state = [_]f64{ 0, 0 };
    var x = [_]f64{ 1, 0, 0, 0, 0 };
    var y: [5]f64 = undefined;
    try dsp.biquad(f64, &pole, &state, &x, &y);
    try testing.expectEqualSlices(f64, &.{ 1, 0.5, 0.25, 0.125, 0.0625 }, &y);
    // the moving sum x[n] + x[n - 1] + x[n - 2] of a step
    const fir = [_]S{.{ .b0 = 1, .b1 = 1, .b2 = 1, .a1 = 0, .a2 = 0 }};
    @memset(&state, 0);
    @memset(&x, 1);
    try dsp.biquad(f64, &fir, &state, &x, &x);
    try testing.expectEqualSlices(f64, &.{ 1, 2, 3, 3, 3 }, &x);
    // two sections at once as one after the other, and split calls as one
    const two = [_]S{ .{ .b0 = 0.2, .b1 = 0.4, .b2 = 0.2, .a1 = -0.3, .a2 = 0.1 }, .{ .b0 = 1, .b1 = -0.5, .b2 = 0.25, .a1 = 0.2, .a2 = -0.05 } };
    var in: [64]f64 = undefined;
    check.fill(f64, &in, 3);
    var both: [64]f64 = undefined;
    var st4: [4]f64 = @splat(0);
    try dsp.biquad(f64, &two, &st4, &in, &both);
    var one: [64]f64 = undefined;
    var st2: [2]f64 = @splat(0);
    try dsp.biquad(f64, two[0..1], &st2, &in, &one);
    @memset(&st2, 0);
    try dsp.biquad(f64, two[1..2], &st2, &one, &one);
    try testing.expectEqualSlices(f64, &both, &one);
    var split: [64]f64 = undefined;
    @memset(&st4, 0);
    try dsp.biquad(f64, &two, &st4, in[0..23], split[0..23]);
    try dsp.biquad(f64, &two, &st4, in[23..], split[23..]);
    try testing.expectEqualSlices(f64, &both, &split);
    try testing.expectError(error.LengthMismatch, dsp.biquad(f64, &two, st4[0..2], &in, &one));
    try testing.expectError(error.LengthMismatch, dsp.biquad(f64, &two, &st4, &in, one[0..3]));
}

/// `upfirdn(h, x, 1, factor)` by its definition, in `f128`.
fn direct(h: []const f64, x: []const f64, factor: usize, k: usize) f128 {
    var s: f128 = 0;
    const t = k * factor;
    for (h, 0..) |hp, p| {
        if (p <= t and t - p < x.len) s += @as(f128, hp) * x[t - p];
    }
    return s;
}

test "decimate: a direct sum for several factors, lengths and strides" {
    const al = testing.allocator;
    var h: [7]f64 = undefined;
    check.fill(f64, &h, 5);
    const bx = try al.alloc(f64, 3 * 200);
    defer al.free(bx);
    check.fill(f64, bx, 6);
    // up to n + m - 1 outputs, three apart
    const by = try al.alloc(f64, 3 * 210);
    defer al.free(by);
    for ([_]usize{ 1, 2, 3, 8 }) |factor| for ([_]usize{ 1, 2, 6, 7, 50, 200 }) |n| for ([_]usize{ 1, 3, 7 }) |m| for ([_][2]isize{ .{ 1, 1 }, .{ -2, 3 } }) |s| {
        const x = try ConstStrided(f64).init(bx[0 .. (n - 1) * @abs(s[0]) + 1], n, s[0]);
        const len = dsp.decimateOutputs(n, m, factor);
        const y = try Strided(f64).init(by[0 .. (len - 1) * @abs(s[1]) + 1], len, s[1]);
        try dsp.decimate(check.io, f64, factor, h[0..m], x, y);
        var xs: [200]f64 = undefined;
        for (0..n) |i| xs[i] = x.get(i);
        for (0..len) |k| try testing.expectApproxEqAbs(@as(f64, @floatCast(direct(h[0..m], xs[0..n], factor, k))), y.get(k), 1e-14);
    };
    var y: [4]f64 = undefined;
    const x = [_]f64{ 1, 2, 3, 4, 5 };
    // [1, 1] taps: full convolution 1 3 5 7 9 5, every second: 1 5 9
    try dsp.decimate(check.io, f64, 2, &.{ 1, 1 }, .of(&x), .of(y[0..3]));
    try testing.expectEqualSlices(f64, &.{ 1, 5, 9 }, y[0..3]);
    try testing.expectError(error.ZeroFactor, dsp.decimate(check.io, f64, 0, &.{1}, .of(&x), .of(&y)));
    try testing.expectError(error.EmptyFilter, dsp.decimate(check.io, f64, 2, &.{}, .of(&x), .of(&y)));
    try testing.expectError(error.LengthMismatch, dsp.decimate(check.io, f64, 2, &.{ 1, 1 }, .of(&x), .of(&y)));
}

/// `upfirdn(h, x, up, down)` by its definition, in `f128`.
fn upDirect(h: []const f64, x: []const f64, up: usize, down: usize, k: usize) f128 {
    var s: f128 = 0;
    const t = k * down;
    for (x, 0..) |xv, j| {
        if (j * up > t or t - j * up >= h.len) continue;
        s += @as(f128, xv) * h[t - j * up];
    }
    return s;
}

test "upfirdn: a direct sum for several up and down rates, lengths and strides" {
    var h: [7]f64 = undefined;
    check.fill(f64, &h, 15);
    var bx: [3 * 30]f64 = undefined;
    check.fill(f64, &bx, 16);
    var by: [3 * 100]f64 = undefined;
    for ([_]usize{ 1, 2, 3 }) |up| for ([_]usize{ 1, 2, 5 }) |down| for ([_]usize{ 1, 5, 30 }) |n| for ([_]usize{ 1, 4, 7 }) |m| for ([_][2]isize{ .{ 1, 1 }, .{ -2, 3 } }) |s| {
        const x = try ConstStrided(f64).init(bx[0 .. (n - 1) * @abs(s[0]) + 1], n, s[0]);
        const len = dsp.upfirdnOutputs(n, m, up, down);
        const y = try Strided(f64).init(by[0 .. (len - 1) * @abs(s[1]) + 1], len, s[1]);
        try dsp.upfirdn(check.io, f64, up, down, h[0..m], x, y);
        var xs: [30]f64 = undefined;
        for (0..n) |i| xs[i] = x.get(i);
        for (0..len) |k| try testing.expectApproxEqAbs(@as(f64, @floatCast(upDirect(h[0..m], xs[0..n], up, down, k))), y.get(k), 1e-14);
    };
    var y: [4]f64 = undefined;
    // [1, 2] up 2 is 1 0 2 0; with [1, 1]: 1 1 2 2 0, every other: 1 2 0
    try dsp.upfirdn(check.io, f64, 2, 2, &.{ 1, 1 }, .of(&[_]f64{ 1, 2 }), .of(y[0..2]));
    try testing.expectEqualSlices(f64, &.{ 1, 2 }, y[0..2]);
    try testing.expectError(error.ZeroFactor, dsp.upfirdn(check.io, f64, 0, 1, &.{1}, .of(&[_]f64{1}), .of(y[0..1])));
}
