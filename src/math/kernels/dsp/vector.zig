//! Scalar operations on vectors, vDSP's `vsadd`, `vsdiv`, `vneg`, `vclip`
//! (#1178), `vma`, `vfill`, `vramp`, `vgen` and `vrvrs` (#1180), over
//! `kernels.elementwise`' drivers.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const strided = rstd.math.kernels.blas.strided;
const map = @import("../elementwise/map.zig");
const shared = @import("../blas/vector/util.zig");

const Io = std.Io;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const Error = map.Error;

/// `x + α`, correctly rounded; `y` may be `x`.
pub fn addScalar(io: Io, comptime T: type, alpha: T, x: ConstStrided(T), y: Strided(T)) Error!void {
    comptime realOnly(T, "addScalar");
    return map.withScalar(io, T, .add, alpha, x, y);
}

/// `x / α`, correctly rounded; `y` may be `x`.
pub fn divideByScalar(io: Io, comptime T: type, alpha: T, x: ConstStrided(T), y: Strided(T)) Error!void {
    comptime realOnly(T, "divideByScalar");
    return map.withScalar(io, T, .div, alpha, x, y);
}

/// `−x`, exact, real or complex; `y` may be `x`.
pub fn negate(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return map.each(io, T, T, Negate(T){}, x, y);
}

/// `x` held to `[lo, hi]`, `min(max(x, lo), hi)` as NumPy's `clip` (all
/// `hi` where `lo > hi`); a NaN element stays NaN. `y` may be `x`.
pub fn clip(io: Io, comptime T: type, lo: T, hi: T, x: ConstStrided(T), y: Strided(T)) Error!void {
    comptime realOnly(T, "clip");
    return map.each(io, T, T, Clip(T){ .lo = lo, .hi = hi }, x, y);
}

/// `a·b + c`, fused where the core has an instruction (`vector/util.zig`'s
/// `mulAdd`), else rounded twice; the same bits in `@Vector` blocks and
/// element by element. `d` may be any input.
pub fn multiplyAdd(io: Io, comptime T: type, a: ConstStrided(T), b: ConstStrided(T), c: ConstStrided(T), d: Strided(T)) Error!void {
    comptime realOnly(T, "multiplyAdd");
    return map.each3(io, T, MulAdd(T){}, a, b, c, d);
}

/// Every element `α`.
pub fn fill(io: Io, comptime T: type, alpha: T, y: Strided(T)) Io.Cancelable!void {
    return map.generate(io, T, Fill(T){ .alpha = alpha }, y);
}

/// `start + i·step`, each computed from `i`, not accumulated.
pub fn ramp(io: Io, comptime T: type, start: T, step: T, y: Strided(T)) Io.Cancelable!void {
    comptime realOnly(T, "ramp");
    return map.generate(io, T, Ramp(T){ .start = start, .step = step }, y);
}

/// `y.n` points from `start` to `stop`, both included, as NumPy 2.3.5's
/// `linspace` (`numpy/_core/function_base.py`): `i·step + start` for
/// `step = (stop − start) / (n − 1)`, `i / (n − 1) · (stop − start) + start`
/// where that step underflows to 0, and the last point `stop` exactly. One
/// point is `start`.
pub fn linspace(io: Io, comptime T: type, start: T, stop: T, y: Strided(T)) Io.Cancelable!void {
    comptime realOnly(T, "linspace");
    const n = y.n;
    if (n == 0) return;
    if (n == 1) {
        y.data[y.index(0)] = start;
        return;
    }
    const div: T = @floatFromInt(n - 1);
    const delta = stop - start;
    const step = delta / div;
    try map.generate(io, T, Linspace(T){ .start = start, .delta = delta, .div = div, .step = step }, y);
    y.data[y.index(n - 1)] = stop;
}

/// `y[i] = x[n − 1 − i]`, a copy from the reversed view; in place by swaps
/// when `y` is `x`. `y` must not otherwise overlap `x`.
pub fn reverse(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    try x.sameLength(y);
    const n = x.n;
    if (n > 1 and x.data.ptr == y.data.ptr and x.stride == y.stride) {
        for (0..n / 2) |i| mem.swap(T, &y.data[y.index(i)], &y.data[y.index(n - 1 - i)]);
        return;
    }
    const back: ConstStrided(T) = .{ .data = x.data, .n = n, .stride = -x.stride };
    return map.each(io, T, T, Copy(T){}, back, y);
}

fn MulAdd(comptime T: type) type {
    return struct {
        pub fn one(_: @This(), a: T, b: T, c: T) T {
            return shared.mulAdd(T, a, b, c);
        }

        pub fn vector(_: @This(), comptime L: comptime_int, a: @Vector(L, T), b: @Vector(L, T), c: @Vector(L, T)) @Vector(L, T) {
            return shared.mulAdd(@Vector(L, T), a, b, c);
        }
    };
}

fn Fill(comptime T: type) type {
    return struct {
        alpha: T,

        pub fn at(f: @This(), _: usize) T {
            return f.alpha;
        }
    };
}

fn Ramp(comptime T: type) type {
    return struct {
        start: T,
        step: T,

        pub fn at(r: @This(), i: usize) T {
            return r.start + @as(T, @floatFromInt(i)) * r.step;
        }
    };
}

fn Linspace(comptime T: type) type {
    return struct {
        start: T,
        delta: T,
        div: T,
        step: T,

        pub fn at(l: @This(), i: usize) T {
            const k: T = @floatFromInt(i);
            return if (l.step == 0) k / l.div * l.delta + l.start else k * l.step + l.start;
        }
    };
}

fn Copy(comptime T: type) type {
    return struct {
        pub fn one(_: @This(), v: T) T {
            return v;
        }

        pub fn vector(_: @This(), comptime L: comptime_int, v: @Vector(L, T)) @Vector(L, T) {
            return v;
        }
    };
}

fn Negate(comptime T: type) type {
    return struct {
        pub fn one(_: @This(), v: T) T {
            return if (comptime isComplex(T)) v.neg() else -v;
        }

        pub fn vector(_: @This(), comptime L: comptime_int, v: @Vector(L, T)) @Vector(L, T) {
            return -v;
        }
    };
}

fn Clip(comptime T: type) type {
    return struct {
        lo: T,
        hi: T,

        pub fn one(c: @This(), v: T) T {
            return if (std.math.isNan(v)) v else @min(@max(v, c.lo), c.hi);
        }

        pub fn vector(c: @This(), comptime L: comptime_int, v: @Vector(L, T)) @Vector(L, T) {
            const lo: @Vector(L, T) = @splat(c.lo);
            const hi: @Vector(L, T) = @splat(c.hi);
            const held: @Vector(L, T) = @min(@max(v, lo), hi);
            return @select(T, v != v, v, held);
        }
    };
}

fn realOnly(comptime T: type, comptime name: []const u8) void {
    if (isComplex(T)) @compileError("rstd.math.kernels.dsp." ++ name ++ ": real only");
}
