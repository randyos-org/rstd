//! The elementwise drivers: `y[i] = f(x[i])` and `z[i] = f(x[i], y[i])`
//! over strided views, `@Vector` blocks where every view has stride 1, a
//! scalar loop otherwise. Threaded by chunks that start on the BLAS's
//! quantum, so each element takes the path, and gets the bits, one call
//! would give it (#614).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const threading = @import("../blas/threading/__root__.zig");
const strided = rstd.math.kernels.blas.strided;
const shared = @import("../blas/vector/util.zig");
const core = @import("../blas/blas1/interface/__root__.zig");
const scalar = @import("../../scalar.zig");

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const Error = strided.LengthError || Io.Cancelable;

/// The one-input functions.
pub const Unary = enum { sqrt, exp, exp2, log, log2, log10, sin, cos, tan, abs, floor, ceil, trunc, round, inverseSqrt, reciprocal, cbrt, expm1, log1p, asin, acos, atan, sinh, cosh, tanh, asinh, acosh, atanh, lgamma, tgamma, angle, conjugate };

/// The two-input functions.
pub const Binary = enum { add, sub, mul, div, hypot, pow, atan2 };

/// Whether `op` has a `@Vector` form; the others go element by element.
fn vectorUnary(comptime op: Unary) bool {
    return switch (op) {
        .cbrt, .expm1, .log1p, .asin, .acos, .atan, .sinh, .cosh, .tanh, .asinh, .acosh, .atanh, .lgamma, .tgamma => false,
        else => true,
    };
}

fn vectorBinary(comptime op: Binary) bool {
    return switch (op) {
        .hypot, .pow, .atan2 => false,
        else => true,
    };
}

/// 1 as `V`, a float or a vector of them.
inline fn one(comptime V: type) V {
    return if (@typeInfo(V) == .vector) @splat(1) else 1;
}

/// Whether `T` goes through `@Vector` blocks: the IEEE types the targets'
/// vectors hold, not `f64` on the x87.
pub fn vectorized(comptime T: type) bool {
    return switch (T) {
        f16, f32 => true,
        f64 => !scalar.x87_f64,
        else => false,
    };
}

/// `op` of a real `v`, a scalar or a vector.
inline fn unaryReal(comptime op: Unary, v: anytype) @TypeOf(v) {
    return switch (op) {
        .sqrt => @sqrt(v),
        .exp => @exp(v),
        .exp2 => @exp2(v),
        .log => @log(v),
        .log2 => @log2(v),
        .log10 => @log10(v),
        // right on the x87 too (issue #481)
        .sin => scalar.sin(v),
        .cos => scalar.cos(v),
        .tan => scalar.tan(v),
        .abs => @abs(v),
        // exact on the x87 too (issue #264)
        .floor => if (@typeInfo(@TypeOf(v)) == .vector) @floor(v) else scalar.floor(v),
        .ceil => if (@typeInfo(@TypeOf(v)) == .vector) @ceil(v) else scalar.ceil(v),
        .trunc => @trunc(v),
        .round => if (@typeInfo(@TypeOf(v)) == .vector) @round(v) else scalar.round(v),
        .inverseSqrt => one(@TypeOf(v)) / @sqrt(v),
        .reciprocal => one(@TypeOf(v)) / v,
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
        .angle, .conjugate => @compileError("rstd.math.kernels.elementwise." ++ @tagName(op) ++ ": complex only"),
    };
}

/// `op` of one element; complex: `abs` by `std.math.hypot`, no overflow,
/// `angle`, `conjugate` and `exp` by `std.math.complex`.
inline fn unaryOne(comptime T: type, comptime op: Unary, v: T) Out(T, op) {
    if (comptime isComplex(T)) return switch (op) {
        .abs => std.math.hypot(v.re, v.im),
        .angle => std.math.complex.arg(v),
        .conjugate => v.conjugate(),
        .exp => std.math.complex.exp(v),
        else => @compileError("rstd.math.kernels.elementwise." ++ @tagName(op) ++ ": real only"),
    };
    return unaryReal(op, v);
}

inline fn binaryOne(comptime T: type, comptime op: Binary, a: T, b: T) T {
    if (comptime isComplex(T)) return switch (op) {
        .add => a.add(b),
        .sub => a.sub(b),
        .mul => a.mul(b),
        .div => a.div(b),
        else => @compileError("rstd.math.kernels.elementwise." ++ @tagName(op) ++ ": real only"),
    };
    return binaryReal(op, a, b);
}

inline fn binaryReal(comptime op: Binary, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return switch (op) {
        .add => a + b,
        .sub => a - b,
        .mul => a * b,
        .div => a / b,
        .hypot => std.math.hypot(a, b),
        .pow => std.math.pow(@TypeOf(a), a, b),
        .atan2 => std.math.atan2(a, b),
    };
}

/// `op`'s output element: `Float(T)` for `abs`, else `T`.
pub fn Out(comptime T: type, comptime op: Unary) type {
    return if (op == .abs or op == .angle) Float(T) else T;
}

/// Element `i` of a view, through `index` for any stride's sign.
inline fn ref(v: anytype, i: usize) @TypeOf(&v.data[0]) {
    return &v.data[v.index(i)];
}

fn unit(v: anytype) bool {
    return v.n <= 1 or v.stride == 1;
}

/// `y[i] = op(x[i])`; `y` may be `x`.
pub fn unary(io: Io, comptime T: type, comptime op: Unary, x: ConstStrided(T), y: Strided(Out(T, op))) Error!void {
    try x.sameLength(y);
    const Ctx = struct {
        x: ConstStrided(T),
        y: Strided(Out(T, op)),

        fn run(c: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and !isComplex(T) and vectorUnary(op)) if (unit(c.x) and unit(c.y)) {
                const L = shared.lanes(T);
                while (i + L <= ch.end) : (i += L) {
                    const v: @Vector(L, T) = c.x.data[i..][0..L].*;
                    c.y.data[i..][0..L].* = unaryReal(op, v);
                }
            };
            while (i < ch.end) : (i += 1) ref(c.y, i).* = unaryOne(T, op, c.x.get(i));
        }
    };
    return run(io, T, x.n, Ctx{ .x = x, .y = y }, Ctx.run);
}

/// `z[i] = op(x[i], y[i])`; `z` may be `x` or `y`.
pub fn binary(io: Io, comptime T: type, comptime op: Binary, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    try x.sameLength(y);
    try x.sameLength(z);
    const Ctx = struct {
        x: ConstStrided(T),
        y: ConstStrided(T),
        z: Strided(T),

        fn run(c: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and !isComplex(T) and vectorBinary(op)) if (unit(c.x) and unit(c.y) and unit(c.z)) {
                const L = shared.lanes(T);
                while (i + L <= ch.end) : (i += L) {
                    const a: @Vector(L, T) = c.x.data[i..][0..L].*;
                    const b: @Vector(L, T) = c.y.data[i..][0..L].*;
                    c.z.data[i..][0..L].* = binaryReal(op, a, b);
                }
            };
            while (i < ch.end) : (i += 1) ref(c.z, i).* = binaryOne(T, op, c.x.get(i), c.y.get(i));
        }
    };
    return run(io, T, x.n, Ctx{ .x = x, .y = y, .z = z }, Ctx.run);
}

/// `y[i] = f.one(x[i])` for a function value `f` (a struct whose `one`
/// maps a `T` to a `U`); where `f` has `vector(f, comptime L, v)`, the
/// `@Vector` form of `one` with the same bits, stride-1 views go through
/// it. `y` may be `x`.
pub fn each(io: Io, comptime T: type, comptime U: type, f: anytype, x: ConstStrided(T), y: Strided(U)) Error!void {
    try x.sameLength(y);
    const F = @TypeOf(f);
    const Ctx = struct {
        x: ConstStrided(T),
        y: Strided(U),
        f: F,

        fn run(c: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and !isComplex(T) and T == U and @hasDecl(F, "vector")) if (unit(c.x) and unit(c.y)) {
                const L = shared.lanes(T);
                while (i + L <= ch.end) : (i += L) {
                    const v: @Vector(L, T) = c.x.data[i..][0..L].*;
                    c.y.data[i..][0..L].* = c.f.vector(L, v);
                }
            };
            while (i < ch.end) : (i += 1) ref(c.y, i).* = c.f.one(c.x.get(i));
        }
    };
    return run(io, T, x.n, Ctx{ .x = x, .y = y, .f = f }, Ctx.run);
}

/// `d[i] = f.one(a[i], b[i], c[i])`, as `each` with three inputs, the
/// `@Vector` form `f.vector(L, a, b, c)` where `f` has one; `d` may be
/// any input.
pub fn each3(io: Io, comptime T: type, f: anytype, a: ConstStrided(T), b: ConstStrided(T), c: ConstStrided(T), d: Strided(T)) Error!void {
    try a.sameLength(b);
    try a.sameLength(c);
    try a.sameLength(d);
    const F = @TypeOf(f);
    const Ctx = struct {
        a: ConstStrided(T),
        b: ConstStrided(T),
        c: ConstStrided(T),
        d: Strided(T),
        f: F,

        fn run(k: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and !isComplex(T) and @hasDecl(F, "vector")) if (unit(k.a) and unit(k.b) and unit(k.c) and unit(k.d)) {
                const L = shared.lanes(T);
                while (i + L <= ch.end) : (i += L) {
                    const va: @Vector(L, T) = k.a.data[i..][0..L].*;
                    const vb: @Vector(L, T) = k.b.data[i..][0..L].*;
                    const vc: @Vector(L, T) = k.c.data[i..][0..L].*;
                    k.d.data[i..][0..L].* = k.f.vector(L, va, vb, vc);
                }
            };
            while (i < ch.end) : (i += 1) ref(k.d, i).* = k.f.one(k.a.get(i), k.b.get(i), k.c.get(i));
        }
    };
    return run(io, T, a.n, Ctx{ .a = a, .b = b, .c = c, .d = d, .f = f }, Ctx.run);
}

/// `z[i] = f.one(x[i], y[i])`, as `each` with two inputs, the `@Vector`
/// form `f.vector(L, a, b)` where `f` has one; `z` may be `x` or `y`.
pub fn eachPair(io: Io, comptime T: type, f: anytype, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    try x.sameLength(y);
    try x.sameLength(z);
    const F = @TypeOf(f);
    const Ctx = struct {
        x: ConstStrided(T),
        y: ConstStrided(T),
        z: Strided(T),
        f: F,

        fn run(c: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and !isComplex(T) and @hasDecl(F, "vector")) if (unit(c.x) and unit(c.y) and unit(c.z)) {
                const L = shared.lanes(T);
                while (i + L <= ch.end) : (i += L) {
                    const a: @Vector(L, T) = c.x.data[i..][0..L].*;
                    const b: @Vector(L, T) = c.y.data[i..][0..L].*;
                    c.z.data[i..][0..L].* = c.f.vector(L, a, b);
                }
            };
            while (i < ch.end) : (i += 1) ref(c.z, i).* = c.f.one(c.x.get(i), c.y.get(i));
        }
    };
    return run(io, T, x.n, Ctx{ .x = x, .y = y, .z = z, .f = f }, Ctx.run);
}

/// `y[i] = f.at(i)` for a function value `f` of the index.
pub fn generate(io: Io, comptime T: type, f: anytype, y: Strided(T)) Io.Cancelable!void {
    const Ctx = struct {
        y: Strided(T),
        f: @TypeOf(f),

        fn run(c: @This(), ch: threading.Chunk) void {
            for (ch.start..ch.end) |i| ref(c.y, i).* = c.f.at(i);
        }
    };
    return run(io, T, y.n, Ctx{ .y = y, .f = f }, Ctx.run);
}

/// `y[i] = op(x[i], b)` for one scalar `b`; `y` may be `x`.
pub fn withScalar(io: Io, comptime T: type, comptime op: Binary, b: T, x: ConstStrided(T), y: Strided(T)) Error!void {
    try x.sameLength(y);
    const Ctx = struct {
        x: ConstStrided(T),
        b: T,
        y: Strided(T),

        fn run(c: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and !isComplex(T) and vectorBinary(op)) if (unit(c.x) and unit(c.y)) {
                const L = shared.lanes(T);
                const v: @Vector(L, T) = @splat(c.b);
                while (i + L <= ch.end) : (i += L) {
                    const a: @Vector(L, T) = c.x.data[i..][0..L].*;
                    c.y.data[i..][0..L].* = binaryReal(op, a, v);
                }
            };
            while (i < ch.end) : (i += 1) ref(c.y, i).* = binaryOne(T, op, c.x.get(i), c.b);
        }
    };
    return run(io, T, x.n, Ctx{ .x = x, .b = b, .y = y }, Ctx.run);
}

/// `s[i], c[i] = f.one(x[i])` for a function value `f` whose `one` maps a
/// `T` to two; where `f` has `vector(f, comptime L, v)`, the `@Vector` form
/// with the same bits, stride-1 views go through it. Either output may be
/// `x`.
pub fn each2(io: Io, comptime T: type, f: anytype, x: ConstStrided(T), s: Strided(T), c: Strided(T)) Error!void {
    try x.sameLength(s);
    try x.sameLength(c);
    const F = @TypeOf(f);
    const Ctx = struct {
        x: ConstStrided(T),
        s: Strided(T),
        c: Strided(T),
        f: F,

        fn run(k: @This(), ch: threading.Chunk) void {
            var i = ch.start;
            if (comptime vectorized(T) and @hasDecl(F, "vector")) if (unit(k.x) and unit(k.s) and unit(k.c)) {
                const L = shared.lanes(T);
                while (i + L <= ch.end) : (i += L) {
                    const r = k.f.vector(L, k.x.data[i..][0..L].*);
                    k.s.data[i..][0..L].* = r[0];
                    k.c.data[i..][0..L].* = r[1];
                }
            };
            while (i < ch.end) : (i += 1) {
                const r = k.f.one(k.x.get(i));
                ref(k.s, i).* = r[0];
                ref(k.c, i).* = r[1];
            }
        }
    };
    return run(io, T, x.n, Ctx{ .x = x, .s = s, .c = c, .f = f }, Ctx.run);
}

/// `s[i] = sin(x[i])` and `c[i] = cos(x[i])`, `sin`'s and `cos`'s bits;
/// either output may be `x`.
pub fn sinCos(io: Io, comptime T: type, x: ConstStrided(T), s: Strided(T), c: Strided(T)) Error!void {
    const Plain = struct {
        pub fn vector(_: @This(), comptime L: comptime_int, v: @Vector(L, T)) [2]@Vector(L, T) {
            return .{ sinOf(@Vector(L, T), v), cosOf(@Vector(L, T), v) };
        }

        pub fn one(_: @This(), v: T) [2]T {
            return .{ sinOf(T, v), cosOf(T, v) };
        }
    };
    return each2(io, T, Plain{}, x, s, c);
}

/// `@sin` alone in a call: LLVM merges `@sin` and `@cos` of one value into
/// Darwin's `__sincos_stret`, whose bits differ from `@sin`'s on
/// x86_64-macos (#1210, #1211).
noinline fn sinOf(comptime V: type, v: V) V {
    return scalar.sin(v);
}

/// `@cos` alone in a call, as `sinOf`.
noinline fn cosOf(comptime V: type, v: V) V {
    return scalar.cos(v);
}

/// `f` over `n` elements' chunks, on `axpy`'s thresholds.
fn run(io: Io, comptime T: type, n: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), threading.Chunk) void) Io.Cancelable!void {
    if (n == 0) return;
    if (threading.serial(.axpy, T, n)) return f(ctx, .{ .index = 0, .start = 0, .end = n });
    const p = threading.plan(.axpy, T, n, n, .even, core.quantum);
    return threading.forEach(io, &p, ctx, f);
}
