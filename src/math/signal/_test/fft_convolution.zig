//! The FFT's overlap-add (#1189) against the direct sums: every mode, both
//! orders of length, real and complex, convolution and correlation, within
//! `log2(size) eps ‖x‖ ‖h‖`; and `realSize`.

const std = @import("std");
const dsp = @import("../../kernels/dsp/__root__.zig");
const types = @import("../../kernels/blas/types.zig");
const fc = @import("../fft_convolution.zig");
const conv = @import("../convolution.zig");

const testing = std.testing;
const Io = std.Io;
const Complex = std.math.Complex;

fn fill(comptime T: type, v: []T, r: std.Random) void {
    for (v) |*e| {
        if (comptime !types.isComplex(T)) e.* = @floatCast(r.float(f64) * 2 - 1) else e.* = .init(@floatCast(r.float(f64) * 2 - 1), @floatCast(r.float(f64) * 2 - 1));
    }
}

fn norm(comptime T: type, v: []const T) f64 {
    var s: f64 = 0;
    for (v) |e| s += if (comptime types.isComplex(T)) e.re * e.re + e.im * e.im else e * e;
    return @sqrt(s);
}

fn gap(comptime T: type, a: T, b: T) f64 {
    if (comptime types.isComplex(T)) return @max(@abs(@as(f64, a.re) - b.re), @abs(@as(f64, a.im) - b.im));
    return @abs(@as(f64, a) - b);
}

/// `got` against the direct `mode` result, within the FFT's bound.
fn expectNear(comptime T: type, comptime corr: bool, mode: dsp.ConvolutionMode, x: []const T, h: []const T, got: []const T) !void {
    const al = testing.allocator;
    const want = try al.alloc(T, got.len);
    defer al.free(want);
    const f = if (corr) dsp.correlate else dsp.convolve;
    try f(Io.failing, T, mode, .of(x), .of(h), .of(want));
    const size: f64 = @floatFromInt(fc.realSize(x.len + h.len) orelse unreachable);
    const eps: f64 = std.math.floatEps(types.Float(T));
    const bound = 4 * (std.math.log2(size) + 4) * eps * norm(T, x) * norm(T, h);
    for (want, got, 0..) |w, g, k| if (gap(T, w, g) > bound) {
        std.debug.print("{s} corr={} {s} n={d} m={d} k={d}: gap {e}, bound {e}\n", .{ @typeName(T), corr, @tagName(mode), x.len, h.len, k, gap(T, w, g), bound });
        return error.TestUnexpectedResult;
    };
}

test "fft convolution: the direct sums' values, every mode and order, real and complex" {
    const al = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(21);
    inline for (.{ f32, f64, Complex(f32), Complex(f64) }) |T| {
        for ([_][2]usize{ .{ 1, 1 }, .{ 5, 1 }, .{ 1, 7 }, .{ 31, 3 }, .{ 100, 33 }, .{ 33, 100 }, .{ 1000, 64 }, .{ 700, 700 }, .{ 5000, 129 }, .{ 129, 3001 } }) |nm| {
            const x = try al.alloc(T, nm[0]);
            defer al.free(x);
            const h = try al.alloc(T, nm[1]);
            defer al.free(h);
            fill(T, x, prng.random());
            fill(T, h, prng.random());
            inline for (.{ false, true }) |corr| {
                const whole = try al.alloc(T, x.len + h.len - 1);
                defer al.free(whole);
                try testing.expect(try fc.full(al, T, corr, x, h, whole));
                try expectNear(T, corr, .full, x, h, whole);
                for ([_]dsp.ConvolutionMode{ .same, .valid }) |mode| {
                    const start = dsp.convolutionStart(mode, corr, x.len, h.len);
                    try expectNear(T, corr, mode, x, h, whole[start..][0..dsp.convolutionLength(mode, x.len, h.len)]);
                }
            }
        }
    }
}

test "fft convolution: the public functions take it past the crossover" {
    const al = testing.allocator;
    const io = testing.io;
    var prng: std.Random.DefaultPrng = .init(4);
    const x = try al.alloc(f64, 3000);
    defer al.free(x);
    const h = try al.alloc(f64, 2 * conv.fft_min);
    defer al.free(h);
    fill(f64, x, prng.random());
    fill(f64, h, prng.random());
    try testing.expect(conv.fftWanted(f64, x.len, h.len, x.len + h.len - 1));
    try testing.expect(!conv.fftWanted(f64, x.len, conv.fft_min / 2, x.len));
    try testing.expect(!conv.fftWanted(i32, x.len, h.len, x.len + h.len - 1));
    for ([_]dsp.ConvolutionMode{ .full, .same, .valid }) |mode| {
        const y = try conv.convolveWith(al, io, f64, x, h, .{ .mode = mode });
        defer al.free(y);
        try expectNear(f64, false, mode, x, h, y);
        const c = try conv.correlateWith(al, io, f64, h, x, .{ .mode = mode });
        defer al.free(c);
        try expectNear(f64, true, mode, h, x, c);
    }
}

test "realSize: pffft's next real size" {
    try testing.expectEqual(@as(?usize, 32), fc.realSize(1));
    try testing.expectEqual(@as(?usize, 32), fc.realSize(32));
    try testing.expectEqual(@as(?usize, 64), fc.realSize(33));
    try testing.expectEqual(@as(?usize, 160), fc.realSize(150));
    try testing.expectEqual(@as(?usize, 1 << 26), fc.realSize(1 << 26));
    try testing.expectEqual(@as(?usize, null), fc.realSize((1 << 26) + 1));
}
