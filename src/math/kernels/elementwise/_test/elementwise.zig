//! The elementwise kernels against Zig's scalar builtins, bit for bit, over
//! `@Vector` blocks and strided views, in place, and at any worker count.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const strided = rstd.math.kernels.blas.strided;
const threading = @import("../../blas/threading/__root__.zig");
const check = @import("../../blas/_test/check.zig");
const test_io = @import("../../blas/_test/io.zig");
const scalar = @import("../../../scalar.zig");
const ew = rstd.math.kernels.elementwise;

const testing = std.testing;
const Io = std.Io;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;
const Complex32 = types.Complex32;
const Complex64 = types.Complex64;

const Unary = enum { sqrt, exp, exp2, log, log2, log10, sin, cos, tan, abs, floor, ceil, trunc, round, inverseSqrt, reciprocal, cbrt, expm1, log1p, asin, acos, atan, sinh, cosh, tanh, asinh, acosh, atanh, lgamma, tgamma };
const Binary = enum { add, sub, mul, div, hypot, pow, atan2 };

/// Whether `op` takes complex operands.
fn complexOk(comptime op: Binary) bool {
    return switch (op) {
        .add, .sub, .mul, .div => true,
        .hypot, .pow, .atan2 => false,
    };
}

fn want1(comptime op: Unary, v: anytype) @TypeOf(v) {
    return switch (op) {
        .sqrt => @sqrt(v),
        .exp => @exp(v),
        .exp2 => @exp2(v),
        .log => @log(v),
        .log2 => @log2(v),
        .log10 => @log10(v),
        .sin => scalar.sin(v),
        .cos => scalar.cos(v),
        .tan => scalar.tan(v),
        .abs => @abs(v),
        .floor => scalar.floor(v),
        .ceil => scalar.ceil(v),
        .trunc => @trunc(v),
        .round => scalar.round(v),
        .inverseSqrt => 1 / @sqrt(v),
        .reciprocal => 1 / v,
        .cbrt => std.math.cbrt(v),
        .expm1 => std.math.expm1(v),
        .log1p => std.math.log1p(v),
        .asin => std.math.asin(v),
        .acos => std.math.acos(v),
        .atan => std.math.atan(v),
        .sinh => std.math.sinh(v),
        .cosh => std.math.cosh(v),
        .tanh => std.math.tanh(v),
        .asinh => std.math.asinh(v),
        .acosh => std.math.acosh(v),
        .atanh => std.math.atanh(v),
        .lgamma => std.math.lgamma(@TypeOf(v), v),
        .tgamma => std.math.gamma(@TypeOf(v), v),
    };
}

fn want2(comptime T: type, comptime op: Binary, a: T, b: T) T {
    if (comptime types.isComplex(T)) return switch (op) {
        .add => a.add(b),
        .sub => a.sub(b),
        .mul => a.mul(b),
        .div => a.div(b),
        else => unreachable,
    };
    return switch (op) {
        .add => a + b,
        .sub => a - b,
        .mul => a * b,
        .div => a / b,
        .hypot => std.math.hypot(a, b),
        .pow => std.math.pow(T, a, b),
        .atan2 => std.math.atan2(a, b),
    };
}

fn bits(comptime T: type, v: T) u128 {
    if (comptime types.isComplex(T)) return (@as(u128, bits(@TypeOf(v.re), v.re)) << 64) | bits(@TypeOf(v.im), v.im);
    return @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(v));
}

/// Values in the functions' domains: positive, from 1/16 to about 2.
fn fillPositive(comptime T: type, buf: []T, seed: u64) void {
    check.fill(T, buf, seed);
    for (buf) |*v| v.* = @abs(v.*) + 0.0625;
}

/// The span a view of `n` elements at `stride` needs.
fn span(n: usize, stride: isize) usize {
    return if (n == 0) 0 else (n - 1) * @abs(stride) + 1;
}

const sizes = [_]usize{ 0, 1, 3, 15, 16, 17, 64, 1000, 3001 };
const strides = [_][2]isize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, -3 }, .{ -2, -1 } };

test "one input: each function's builtin, bit for bit, at any stride" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const bx = try al.alloc(T, 3 * 3001);
        defer al.free(bx);
        const by = try al.alloc(T, 3 * 3001);
        defer al.free(by);
        fillPositive(T, bx, 1);
        inline for (comptime std.enums.values(Unary)) |op| {
            for (sizes) |n| for (strides) |s| {
                const x = try ConstStrided(T).init(bx[0..span(n, s[0])], n, s[0]);
                const y = try Strided(T).init(by[0..span(n, s[1])], n, s[1]);
                try @field(ew, @tagName(op))(check.io, T, x, y);
                for (0..n) |i| try testing.expectEqual(bits(T, want1(op, x.get(i))), bits(T, y.get(i)));
            };
        }
    }
}

test "two inputs: exact arithmetic, real and complex, at any stride" {
    const al = testing.allocator;
    inline for (.{ f32, f64, Complex32, Complex64 }) |T| {
        const bx = try al.alloc(T, 3 * 3001);
        defer al.free(bx);
        const by = try al.alloc(T, 3 * 3001);
        defer al.free(by);
        const bz = try al.alloc(T, 3 * 3001);
        defer al.free(bz);
        check.fill(T, bx, 2);
        check.fill(T, by, 3);
        inline for (comptime std.enums.values(Binary)) |op| if (comptime !types.isComplex(T) or complexOk(op)) {
            for (sizes) |n| for (strides) |s| {
                const x = try ConstStrided(T).init(bx[0..span(n, s[0])], n, s[0]);
                const y = try ConstStrided(T).init(by[0..span(n, s[1])], n, s[1]);
                const z = try Strided(T).init(bz[0..span(n, s[1])], n, s[1]);
                try @field(ew, @tagName(op))(check.io, T, x, y, z);
                for (0..n) |i| try testing.expectEqual(bits(T, want2(T, op, x.get(i), y.get(i))), bits(T, z.get(i)));
            };
        };
    }
}

test "hypot: without overflow or underflow" {
    const big = std.math.floatMax(f64) / 2;
    const tiny = std.math.floatTrueMin(f64);
    const x = [_]f64{ 3, big, tiny, -5 };
    const y = [_]f64{ 4, big, tiny, 12 };
    var z: [4]f64 = undefined;
    try ew.hypot(check.io, f64, .of(&x), .of(&y), .of(&z));
    try testing.expectEqualSlices(f64, &.{ 5, std.math.hypot(big, big), std.math.hypot(tiny, tiny), 13 }, &z);
    try testing.expect(std.math.isFinite(z[1]) and z[2] > 0);
}

test "abs of complex: the modulus, without overflow" {
    const big = std.math.floatMax(f64) / 2;
    const x = [_]Complex64{ .init(3, 4), .init(big, big), .init(-0.0, 0), .init(std.math.inf(f64), std.math.nan(f64)) };
    var y: [4]f64 = undefined;
    try ew.abs(check.io, Complex64, .of(&x), .of(&y));
    try testing.expectEqual(5, y[0]);
    try testing.expectEqual(std.math.hypot(big, big), y[1]);
    try testing.expect(std.math.isFinite(y[1]));
    try testing.expectEqual(0, y[2]);
    try testing.expect(std.math.isInf(y[3]));
}

test "in place, and a length mismatch" {
    var x = [_]f64{ 0.25, 4, 9, 16, 25, 36, 49, 64, 81, 100 };
    try ew.sqrt(check.io, f64, .of(&x), .of(&x));
    try testing.expectEqualSlices(f64, &.{ 0.5, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, &x);
    var a = [_]f32{ 1, 2, 3 };
    try ew.mul(check.io, f32, .of(&a), .of(&a), .of(&a));
    try testing.expectEqualSlices(f32, &.{ 1, 4, 9 }, &a);
    var y: [2]f32 = undefined;
    try testing.expectError(error.LengthMismatch, ew.exp(check.io, f32, .of(&a), .of(&y)));
    try testing.expectError(error.LengthMismatch, ew.add(check.io, f32, .of(&a), .of(a[0..2]), .of(&a)));
    try testing.expectError(error.LengthMismatch, ew.add(check.io, f32, .of(&a), .of(&a), .of(&y)));
}

test "round: ties away from zero; floor, ceil and trunc of negatives" {
    const x = [_]f64{ 0.5, 1.5, 2.5, -0.5, -2.5, -1.25 };
    var y: [6]f64 = undefined;
    try ew.round(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ 1, 2, 3, -1, -3, -1 }, &y);
    try ew.floor(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2, -1, -3, -2 }, &y);
    try ew.ceil(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ 1, 2, 3, -0.0, -2, -1 }, &y);
    try ew.trunc(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2, -0.0, -2, -1 }, &y);
}

test "elementwise: one worker's bits at any worker count" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    const al = testing.allocator;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = (1 << 15) + 37;
    const x = try al.alloc(f64, n);
    defer al.free(x);
    fillPositive(f64, x, 9);
    var outs: [test_io.worker_runs.len][]f64 = undefined;
    for (&outs) |*o| o.* = try al.alloc(f64, 2 * n);
    defer for (outs) |o| al.free(o);
    for (outs, 0..) |o, c| {
        const io = runs.io(c);
        // the same chunks at every count: only the workers differ
        threading.test_serial_max = 4096;
        try ew.log(io, f64, .of(x), .of(o[0..n]));
        try ew.div(io, f64, .of(x), .of(o[0..n]), .of(o[n..]));
    }
    try test_io.expectSameBytes(outs);
}

test "powScalar: each element to one exponent, at any stride; pow's special cases" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const bx = try al.alloc(T, 3 * 3001);
        defer al.free(bx);
        const by = try al.alloc(T, 3 * 3001);
        defer al.free(by);
        check.fill(T, bx, 6);
        for ([_]T{ 2, 0.5, -1.5, 3 }) |b| for (sizes) |n| for (strides) |s| {
            const x = try ConstStrided(T).init(bx[0..span(n, s[0])], n, s[0]);
            const y = try Strided(T).init(by[0..span(n, s[1])], n, s[1]);
            try ew.powScalar(check.io, T, b, x, y);
            for (0..n) |i| try testing.expectEqual(bits(T, std.math.pow(T, x.get(i), b)), bits(T, y.get(i)));
        };
    }
    const inf = std.math.inf(f64);
    const x = [_]f64{ -8, 0, -0.0, inf, -inf, 1, -2 };
    const e = [_]f64{ 1.0 / 3.0, -1, -1, -2, 3, std.math.nan(f64), 3 };
    var z: [7]f64 = undefined;
    try ew.pow(check.io, f64, .of(&x), .of(&e), .of(&z));
    for (x, e, z) |a, b, g| try testing.expectEqual(bits(f64, std.math.pow(f64, a, b)), bits(f64, g));
    try testing.expectEqual(-8, z[6]);
    try testing.expect(std.math.isNan(z[0]));
}

test "expm1, log1p: accurate near 0" {
    const x = [_]f64{ 1e-10, -1e-12, 0x1p-60, 0 };
    var y: [4]f64 = undefined;
    try ew.expm1(check.io, f64, .of(&x), .of(&y));
    for (x, y) |a, g| try testing.expectApproxEqRel(a + a * a / 2, g, 1e-15);
    try ew.log1p(check.io, f64, .of(&x), .of(&y));
    for (x, y) |a, g| try testing.expectApproxEqRel(a - a * a / 2, g, 1e-15);
}

test "sincos: sin's and cos's bits at any stride, in place on either output" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }) |T| {
        const bx = try al.alloc(T, 3 * 3001);
        defer al.free(bx);
        const bs = try al.alloc(T, 3 * 3001);
        defer al.free(bs);
        const bc = try al.alloc(T, 3 * 3001);
        defer al.free(bc);
        check.fill(T, bx, 8);
        for (sizes) |n| for (strides) |st| {
            const x = try ConstStrided(T).init(bx[0..span(n, st[0])], n, st[0]);
            const s = try Strided(T).init(bs[0..span(n, st[1])], n, st[1]);
            const c = try Strided(T).init(bc[0..span(n, st[1])], n, st[1]);
            try ew.sincos(check.io, T, x, s, c);
            for (0..n) |i| {
                try testing.expectEqual(bits(T, scalar.sin(x.get(i))), bits(T, s.get(i)));
                try testing.expectEqual(bits(T, scalar.cos(x.get(i))), bits(T, c.get(i)));
            }
        };
    }
    var x = [_]f64{ 0, 0.5, 1, 2, -3, 4, 5, 6, 7, 8 };
    const x0 = x;
    var c: [10]f64 = undefined;
    try ew.sincos(check.io, f64, .of(&x), .of(&x), .of(&c));
    for (x0, x, c) |a, s, k| {
        try testing.expectEqual(scalar.sin(a), s);
        try testing.expectEqual(scalar.cos(a), k);
    }
}

test "atan2: quadrants and signed zeros, y first" {
    const y = [_]f64{ 1, 1, -1, -1, 0.0, -0.0, 0.0, -0.0 };
    const x = [_]f64{ 1, -1, -1, 1, -0.0, -0.0, 1, 1 };
    var z: [8]f64 = undefined;
    try ew.atan2(check.io, f64, .of(&y), .of(&x), .of(&z));
    const pi = std.math.pi;
    try testing.expectEqualSlices(f64, &.{ pi / 4.0, 3.0 * pi / 4.0, -3.0 * pi / 4.0, -pi / 4.0, pi, -pi, 0, -0.0 }, &z);
    try testing.expect(std.math.signbit(z[7]));
}

test "hyperbolic: odd symmetry, domains and infinities" {
    const inf = std.math.inf(f64);
    const x = [_]f64{ 0.75, -0.75, inf, -inf, 0, -0.0 };
    var y: [6]f64 = undefined;
    inline for (.{ "sinh", "tanh", "asinh", "atanh" }) |name| {
        try @field(ew, name)(check.io, f64, .of(&x), .of(&y));
        try testing.expectEqual(-y[0], y[1]);
        try testing.expect(std.math.signbit(y[5]));
    }
    try ew.sinh(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ inf, -inf }, y[2..4]);
    try ew.tanh(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqualSlices(f64, &.{ 1, -1 }, y[2..4]);
    try ew.cosh(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqual(y[0], y[1]);
    try testing.expectEqualSlices(f64, &.{ inf, inf, 1, 1 }, y[2..6]);
    const d = [_]f64{ 0.5, 1, 2, -1 };
    var e: [4]f64 = undefined;
    try ew.acosh(check.io, f64, .of(&d), .of(&e));
    try testing.expect(std.math.isNan(e[0]) and e[1] == 0 and std.math.isNan(e[3]));
    try ew.atanh(check.io, f64, .of(&d), .of(&e));
    try testing.expect(e[1] == inf and std.math.isNan(e[2]) and e[3] == -inf);
}

test "lgamma, tgamma: factorials, half-integers, poles and signs" {
    const x = [_]f64{ 1, 2, 5, 0.5, -0.5, -2, 0, -0.0, 172.5 };
    var y: [9]f64 = undefined;
    try ew.tgamma(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqual(1, y[0]);
    try testing.expectEqual(1, y[1]);
    try testing.expectEqual(24, y[2]);
    try testing.expectApproxEqRel(@sqrt(std.math.pi), y[3], 1e-15);
    try testing.expectApproxEqRel(-2 * @sqrt(std.math.pi), y[4], 1e-15);
    try testing.expect(std.math.isNan(y[5]));
    try testing.expectEqual(std.math.inf(f64), y[6]);
    try testing.expectEqual(-std.math.inf(f64), y[7]);
    try testing.expectEqual(std.math.inf(f64), y[8]);
    try ew.lgamma(check.io, f64, .of(&x), .of(&y));
    try testing.expectEqual(0, y[0]);
    try testing.expectEqual(0, y[1]);
    try testing.expectApproxEqRel(@log(24.0), y[2], 1e-15);
    try testing.expectApproxEqRel(@log(2 * @sqrt(std.math.pi)), y[4], 1e-15);
    try testing.expectEqual(std.math.inf(f64), y[5]);
    try testing.expect(std.math.isFinite(y[8]));
}

test "complex abs, angle, conjugate, exp: std.math's bits at any stride, in place" {
    const al = testing.allocator;
    inline for (.{ Complex32, Complex64 }) |T| {
        const F = @FieldType(T, "re");
        const bx = try al.alloc(T, 3 * 3001);
        defer al.free(bx);
        const by = try al.alloc(T, 3 * 3001);
        defer al.free(by);
        const bf = try al.alloc(F, 3 * 3001);
        defer al.free(bf);
        check.fill(T, bx, 10);
        for (sizes) |n| for (strides) |s| {
            const x = try ConstStrided(T).init(bx[0..span(n, s[0])], n, s[0]);
            const y = try Strided(T).init(by[0..span(n, s[1])], n, s[1]);
            const f = try Strided(F).init(bf[0..span(n, s[1])], n, s[1]);
            try ew.angle(check.io, T, x, f);
            for (0..n) |i| try testing.expectEqual(bits(F, std.math.complex.arg(x.get(i))), bits(F, f.get(i)));
            try ew.abs(check.io, T, x, f);
            for (0..n) |i| try testing.expectEqual(bits(F, std.math.hypot(x.get(i).re, x.get(i).im)), bits(F, f.get(i)));
            try ew.conjugate(check.io, T, x, y);
            for (0..n) |i| try testing.expectEqual(bits(T, x.get(i).conjugate()), bits(T, y.get(i)));
            try ew.exp(check.io, T, x, y);
            for (0..n) |i| try testing.expectEqual(bits(T, std.math.complex.exp(x.get(i))), bits(T, y.get(i)));
        };
    }
    const C = Complex64;
    const pi = std.math.pi;
    var z = [_]C{ .init(1, 0), .init(0, 1), .init(-1, 0), .init(-1, -0.0), .init(0, -1), .init(0, pi) };
    var a: [6]f64 = undefined;
    try ew.angle(check.io, C, .of(&z), .of(&a));
    try testing.expectEqualSlices(f64, &.{ 0, pi / 2.0, pi, -pi, -pi / 2.0, pi / 2.0 }, &a);
    try ew.conjugate(check.io, C, .of(&z), .of(&z));
    try testing.expect(std.math.signbit(z[0].im) and z[1].im == -1 and z[3].im == 0);
    // e^(iπ) = -1, to rounding
    var w = [_]C{ .init(0, pi), .init(-std.math.inf(f64), 1) };
    try ew.exp(check.io, C, .of(&w), .of(&w));
    try testing.expectApproxEqAbs(-1, w[0].re, 1e-15);
    try testing.expectApproxEqAbs(0, w[0].im, 1e-15);
    try testing.expectEqual(0, w[1].re);
}
