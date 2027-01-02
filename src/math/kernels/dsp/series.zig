//! Series over a vector (#1184): running sums, polynomials by Horner, and
//! linear interpolation, vDSP's `vrsum` and `vpoly` and NumPy's `interp`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const strided = rstd.math.kernels.blas.strided;
const map = @import("../elementwise/map.zig");

const Io = std.Io;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const Error = map.Error;
pub const InterpolateError = Error || error{EmptyInput};

/// Running sums in order, `y[i] = x[0] + … + x[i]` (NumPy's and MATLAB's
/// `cumsum`), real or complex; `y` may be `x`.
pub fn cumulativeSum(comptime T: type, x: []const T, y: []T) strided.LengthError!void {
    if (x.len != y.len) return error.LengthMismatch;
    if (x.len == 0) return;
    var s = x[0];
    y[0] = s;
    for (x[1..], y[1..]) |v, *o| {
        s = if (comptime isComplex(T)) s.add(v) else s + v;
        o.* = s;
    }
}

/// The polynomial `coeffs` (highest power first) at each `x`, by Horner
/// from the leading coefficient with a plain multiply and add, as NumPy's
/// `polyval` (which starts from 0, so its infinite `x` is NaN where this
/// is the limit); no coefficients give 0. `y` may be `x`.
pub fn evaluatePolynomial(io: Io, comptime T: type, coeffs: []const T, x: ConstStrided(T), y: Strided(T)) Error!void {
    comptime realOnly(T, "evaluatePolynomial");
    return map.each(io, T, T, Horner(T){ .coeffs = coeffs }, x, y);
}

/// The piecewise-linear function through `(xp, fp)` at each `x`, NumPy's
/// `interp`: `xp` increasing (not checked), the ends held at `fp[0]` and
/// `fp[last]`, exact at the nodes, NaN at a NaN `x`.
pub fn interpolateLinear(io: Io, comptime T: type, xp: []const T, fp: []const T, x: ConstStrided(T), y: Strided(T)) InterpolateError!void {
    comptime realOnly(T, "interpolateLinear");
    if (xp.len != fp.len) return error.LengthMismatch;
    if (xp.len == 0) return error.EmptyInput;
    return map.each(io, T, T, Linear(T){ .xp = xp, .fp = fp }, x, y);
}

fn Horner(comptime T: type) type {
    return struct {
        coeffs: []const T,

        pub fn one(h: @This(), v: T) T {
            if (h.coeffs.len == 0) return 0;
            var r = h.coeffs[0];
            for (h.coeffs[1..]) |c| r = r * v + c;
            return r;
        }

        pub fn vector(h: @This(), comptime L: comptime_int, v: @Vector(L, T)) @Vector(L, T) {
            if (h.coeffs.len == 0) return @splat(0);
            var r: @Vector(L, T) = @splat(h.coeffs[0]);
            for (h.coeffs[1..]) |c| r = r * v + @as(@Vector(L, T), @splat(c));
            return r;
        }
    };
}

fn Linear(comptime T: type) type {
    return struct {
        xp: []const T,
        fp: []const T,

        pub fn one(l: @This(), v: T) T {
            const xp = l.xp;
            const fp = l.fp;
            const last = xp.len - 1;
            if (std.math.isNan(v)) return v;
            if (v <= xp[0]) return fp[0];
            if (v >= xp[last]) return fp[last];
            // the last node at or below v: xp[j] <= v < xp[j + 1]
            var lo: usize = 0;
            var hi: usize = last;
            while (hi - lo > 1) {
                const mid = lo + (hi - lo) / 2;
                if (xp[mid] <= v) lo = mid else hi = mid;
            }
            const slope = (fp[lo + 1] - fp[lo]) / (xp[lo + 1] - xp[lo]);
            // NumPy's fallbacks where the slope is infinite or NaN
            var r = slope * (v - xp[lo]) + fp[lo];
            if (std.math.isNan(r)) {
                r = slope * (v - xp[lo + 1]) + fp[lo + 1];
                if (std.math.isNan(r) and fp[lo] == fp[lo + 1]) r = fp[lo];
            }
            return r;
        }
    };
}

fn realOnly(comptime T: type, comptime name: []const u8) void {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.dsp." ++ name ++ ": " ++ @typeName(T) ++ " is not a float type");
}
