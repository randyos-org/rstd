//! The scalar operations on vectors against their scalar formulas, bit for
//! bit, over `@Vector` blocks and strided views, in place.

const std = @import("std");
const types = @import("../../blas/types.zig");
const strided = @import("../../blas/strided.zig");
const check = @import("../../blas/_test/check.zig");
const dsp = @import("../__root__.zig");

const testing = std.testing;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;
const Complex64 = types.Complex64;

const sizes = [_]usize{ 0, 1, 3, 15, 16, 17, 64, 1000, 3001 };
const strides = [_][2]isize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, -3 }, .{ -2, -1 } };

fn span(n: usize, stride: isize) usize {
    return if (n == 0) 0 else (n - 1) * @abs(stride) + 1;
}

fn bits(comptime T: type, v: T) u64 {
    return if (T == f32) @as(u32, @bitCast(v)) else @bitCast(v);
}

const Op = enum { add, div, negate, clip };

fn want(comptime T: type, op: Op, v: T) T {
    return switch (op) {
        .add => v + 0.375,
        .div => v / 3,
        .negate => -v,
        .clip => if (std.math.isNan(v)) v else @min(@max(v, -0.5), 1.25),
    };
}

test "addScalar, divideByScalar, negate, clip: the scalar formulas, bit for bit, at any stride" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const bx = try al.alloc(T, 3 * 3001);
        defer al.free(bx);
        const by = try al.alloc(T, 3 * 3001);
        defer al.free(by);
        check.fill(T, bx, 4);
        // NaNs among them, for clip
        for (0..bx.len / 97) |k| bx[97 * k + 5] = std.math.nan(T);
        for (std.enums.values(Op)) |op| for (sizes) |n| for (strides) |s| {
            const x = try ConstStrided(T).init(bx[0..span(n, s[0])], n, s[0]);
            const y = try Strided(T).init(by[0..span(n, s[1])], n, s[1]);
            switch (op) {
                .add => try dsp.addScalar(check.io, T, 0.375, x, y),
                .div => try dsp.divideByScalar(check.io, T, 3, x, y),
                .negate => try dsp.negate(check.io, T, x, y),
                .clip => try dsp.clip(check.io, T, -0.5, 1.25, x, y),
            }
            for (0..n) |i| try testing.expectEqual(bits(T, want(T, op, x.get(i))), bits(T, y.get(i)));
        };
    }
}

test "clip: NaN, infinities, signed zeros, reversed bounds; negate of complex, in place" {
    const inf = std.math.inf(f64);
    var x = [_]f64{ std.math.nan(f64), inf, -inf, -0.0, 0.0, 2, -3, 0.5, 1, 1, 1, 1, 1, 1, 1, 1, 1 };
    try dsp.clip(check.io, f64, -1, 1, .of(&x), .of(&x));
    try testing.expect(std.math.isNan(x[0]));
    try testing.expectEqualSlices(f64, &.{ 1, -1, -0.0, 0.0, 1, -1, 0.5 }, x[1..8]);
    try testing.expect(std.math.signbit(x[3]));
    var r = [_]f64{ -5, 0, 5 };
    try dsp.clip(check.io, f64, 2, 1, .of(&r), .of(&r));
    try testing.expectEqualSlices(f64, &.{ 1, 1, 1 }, &r);
    var z = [_]Complex64{ .init(1, -2), .init(-0.0, 3) };
    try dsp.negate(check.io, Complex64, .of(&z), .of(&z));
    try testing.expectEqual(-1, z[0].re);
    try testing.expectEqual(2, z[0].im);
    try testing.expect(!std.math.signbit(z[1].re));
    var a = [_]f32{ 1, 2 };
    var b: [3]f32 = undefined;
    try testing.expectError(error.LengthMismatch, dsp.addScalar(check.io, f32, 1, .of(&a), .of(&b)));
}
