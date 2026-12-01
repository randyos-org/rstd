//! Scalar operations on vectors, vDSP's `vsadd`, `vsdiv`, `vneg` and
//! `vclip` (#1178), over `kernels.elementwise`' drivers.

const std = @import("std");
const types = @import("../blas/types.zig");
const strided = @import("../blas/strided.zig");
const map = @import("../elementwise/map.zig");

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
