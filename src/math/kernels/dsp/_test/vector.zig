//! The scalar operations on vectors against their scalar formulas, bit for
//! bit, over `@Vector` blocks and strided views, in place.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../blas/_test/check.zig");
const dsp = rstd.math.kernels.dsp;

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

test "multiplyAdd: vector util's mulAdd bit for bit at any stride, in place" {
    const shared = @import("../../blas/vector/util.zig");
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        var bufs: [4][]T = undefined;
        for (&bufs, 0..) |*b, k| {
            b.* = try al.alloc(T, 3 * 3001);
            check.fill(T, b.*, 20 + k);
        }
        defer for (bufs) |b| al.free(b);
        for (sizes) |n| for (strides) |s| {
            const a = try ConstStrided(T).init(bufs[0][0..span(n, s[0])], n, s[0]);
            const b = try ConstStrided(T).init(bufs[1][0..span(n, s[1])], n, s[1]);
            const c = try ConstStrided(T).init(bufs[2][0..span(n, s[0])], n, s[0]);
            const d = try Strided(T).init(bufs[3][0..span(n, s[1])], n, s[1]);
            try dsp.multiplyAdd(check.io, T, a, b, c, d);
            for (0..n) |i| try testing.expectEqual(bits(T, shared.mulAdd(T, a.get(i), b.get(i), c.get(i))), bits(T, d.get(i)));
        };
    }
    var x = [_]f64{ 1, 2, 3 };
    try dsp.multiplyAdd(check.io, f64, .of(&x), .of(&x), .of(&x), .of(&x));
    try testing.expectEqualSlices(f64, &.{ 2, 6, 12 }, &x);
}

test "fill, ramp, linspace: each point from its index" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const by = try al.alloc(T, 3 * 3001);
        defer al.free(by);
        for (sizes) |n| for ([_]isize{ 1, -2 }) |st| {
            const y = try Strided(T).init(by[0..span(n, st)], n, st);
            try dsp.fill(check.io, T, 0.25, y);
            for (0..n) |i| try testing.expectEqual(0.25, y.get(i));
            try dsp.ramp(check.io, T, -1, 0.1, y);
            for (0..n) |i| try testing.expectEqual(bits(T, -1 + @as(T, @floatFromInt(i)) * 0.1), bits(T, y.get(i)));
            try dsp.linspace(check.io, T, -2, 3, y);
            if (n > 0) {
                try testing.expectEqual(-2, y.get(0));
                try testing.expectEqual(@as(T, if (n == 1) -2 else 3), y.get(n - 1));
            }
            if (n > 2) {
                const step: T = 5 / @as(T, @floatFromInt(n - 1));
                for (0..n - 1) |i| try testing.expectEqual(bits(T, @as(T, @floatFromInt(i)) * step + -2), bits(T, y.get(i)));
            }
        };
    }
    // a span whose step underflows: i / (n - 1) · delta + start
    var t: [3]f64 = undefined;
    const tiny = std.math.floatTrueMin(f64);
    try dsp.linspace(check.io, f64, 0, tiny, .of(&t));
    try testing.expectEqualSlices(f64, &.{ 0, 0.5 * tiny, tiny }, &t);
    const C = Complex64;
    var z: [3]C = undefined;
    try dsp.fill(check.io, C, .init(1, -1), .of(&z));
    for (z) |v| try testing.expect(v.re == 1 and v.im == -1);
}

test "reverse: a copy at any stride, and in place" {
    const al = testing.allocator;
    const bx = try al.alloc(f64, 3 * 3001);
    defer al.free(bx);
    const by = try al.alloc(f64, 3 * 3001);
    defer al.free(by);
    check.fill(f64, bx, 30);
    for (sizes) |n| for (strides) |s| {
        const x = try ConstStrided(f64).init(bx[0..span(n, s[0])], n, s[0]);
        const y = try Strided(f64).init(by[0..span(n, s[1])], n, s[1]);
        try dsp.reverse(check.io, f64, x, y);
        for (0..n) |i| try testing.expectEqual(x.get(n - 1 - i), y.get(i));
    };
    for ([_]usize{ 0, 1, 2, 5, 6, 1001 }) |n| {
        const x = bx[0..n];
        const copy = try al.dupe(f64, x);
        defer al.free(copy);
        try dsp.reverse(check.io, f64, .of(x), .of(x));
        for (0..n) |i| try testing.expectEqual(copy[n - 1 - i], x[i]);
    }
}
