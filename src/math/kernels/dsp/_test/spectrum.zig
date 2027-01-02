//! The spectra against their formulas, bit for bit, at any stride.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../blas/_test/check.zig");
const dsp = rstd.math.kernels.dsp;

const testing = std.testing;
const Complex = std.math.Complex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

const sizes = [_]usize{ 0, 1, 3, 15, 16, 17, 64, 1000, 3001 };
const strides = [_][2]isize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, -3 }, .{ -2, -1 } };

fn span(n: usize, stride: isize) usize {
    return if (n == 0) 0 else (n - 1) * @abs(stride) + 1;
}

fn bits(comptime T: type, v: T) u64 {
    return if (T == f32) @as(u32, @bitCast(v)) else @bitCast(v);
}

test "absSquared, toDecibels, split and join: the formulas, bit for bit, at any stride" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const C = Complex(T);
        const bz = try al.alloc(C, 3 * 3001);
        defer al.free(bz);
        const bw = try al.alloc(C, 3 * 3001);
        defer al.free(bw);
        const br = try al.alloc(T, 3 * 3001);
        defer al.free(br);
        const bi = try al.alloc(T, 3 * 3001);
        defer al.free(bi);
        check.fill(C, bz, 12);
        for (sizes) |n| for (strides) |s| {
            const z = try ConstStrided(C).init(bz[0..span(n, s[0])], n, s[0]);
            const re = try Strided(T).init(br[0..span(n, s[1])], n, s[1]);
            const im = try Strided(T).init(bi[0..span(n, s[1])], n, s[1]);
            try dsp.absSquared(check.io, T, z, re);
            for (0..n) |i| {
                const v = z.get(i);
                try testing.expectEqual(bits(T, v.re * v.re + v.im * v.im), bits(T, re.get(i)));
            }
            // powers in, decibels out, in place
            try dsp.toDecibels(check.io, T, .power, 0.5, re.toConst(), re);
            for (0..n) |i| {
                const v = z.get(i);
                const p = v.re * v.re + v.im * v.im;
                try testing.expectEqual(bits(T, 10 * @log10(p / 0.5)), bits(T, re.get(i)));
            }
            try dsp.splitComplex(check.io, T, z, re, im);
            for (0..n) |i| {
                try testing.expectEqual(z.get(i).re, re.get(i));
                try testing.expectEqual(z.get(i).im, im.get(i));
            }
            const w = try Strided(C).init(bw[0..span(n, s[0])], n, s[0]);
            try dsp.joinComplex(check.io, T, re.toConst(), im.toConst(), w);
            for (0..n) |i| try testing.expect(std.meta.eql(z.get(i), w.get(i)));
        };
    }
}

test "toDecibels: amplitude, zero and negative inputs; length mismatches" {
    const x = [_]f64{ 10, 1, 0, -1, 100 };
    var y: [5]f64 = undefined;
    try dsp.toDecibels(check.io, f64, .amplitude, 1, .of(&x), .of(&y));
    try testing.expectEqual(20, y[0]);
    try testing.expectEqual(0, y[1]);
    try testing.expectEqual(-std.math.inf(f64), y[2]);
    try testing.expect(std.math.isNan(y[3]));
    try testing.expectEqual(40, y[4]);
    const z = [_]Complex(f32){ .init(3, 4), .init(1, 1) };
    var r: [2]f32 = undefined;
    var i: [1]f32 = undefined;
    try testing.expectError(error.LengthMismatch, dsp.splitComplex(check.io, f32, .of(&z), .of(&r), .of(&i)));
    var w: [2]Complex(f32) = undefined;
    try testing.expectError(error.LengthMismatch, dsp.joinComplex(check.io, f32, .of(&r), .of(&i), .of(&w)));
    try dsp.absSquared(check.io, f32, .of(&z), .of(&r));
    try testing.expectEqualSlices(f32, &.{ 25, 2 }, &r);
}
