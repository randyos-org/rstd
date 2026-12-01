//! Filters (#1186): cascaded biquads, SciPy's `sosfilt`, and FIR
//! decimation, SciPy's `upfirdn` with no upsampling.

const std = @import("std");
const strided = @import("../blas/strided.zig");
const map = @import("../elementwise/map.zig");

const Io = std.Io;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const BiquadError = strided.LengthError;
pub const DecimateError = map.Error || error{ ZeroFactor, EmptyFilter };

/// A second-order section, SciPy's `sos` row `[b0, b1, b2, 1, a1, a2]`:
/// `(b0 + b1 z⁻¹ + b2 z⁻²) / (1 + a1 z⁻¹ + a2 z⁻²)`.
pub fn BiquadSection(comptime T: type) type {
    return struct { b0: T, b1: T, b2: T, a1: T, a2: T };
}

/// `x` through the cascade `sections` in direct form II transposed, step
/// for step SciPy 1.18.1's `scipy/signal/_sosfilt.pyx`. `state` holds two
/// values per section, kept across calls; zeros start a fresh filter. `y`
/// may be `x`.
pub fn biquad(comptime T: type, sections: []const BiquadSection(T), state: []T, x: []const T, y: []T) BiquadError!void {
    comptime checkFloat(T);
    if (state.len != 2 * sections.len or x.len != y.len) return error.LengthMismatch;
    for (x, y) |v, *o| {
        var cur = v;
        for (sections, 0..) |s, k| {
            const z = state[2 * k ..][0..2];
            const new = s.b0 * cur + z[0];
            z[0] = s.b1 * cur - s.a1 * new + z[1];
            z[1] = s.b2 * cur - s.a2 * new;
            cur = new;
        }
        o.* = cur;
    }
}

/// The full convolution of `x` with `filter`, every `factor`th sample:
/// SciPy's `upfirdn(filter, x, 1, factor)`, `ceil((n + m − 1) / factor)`
/// outputs, each sum in its order (`scipy/signal/_upfirdn_apply.pyx`,
/// v1.18.1: `x`'s index rising). Threaded over the outputs.
pub fn decimate(io: Io, comptime T: type, factor: usize, filter: []const T, x: ConstStrided(T), y: Strided(T)) DecimateError!void {
    comptime checkFloat(T);
    if (factor == 0) return error.ZeroFactor;
    if (filter.len == 0) return error.EmptyFilter;
    if (y.n != outputs(x.n, filter.len, factor)) return error.LengthMismatch;
    return map.generate(io, T, Decimate(T){ .factor = factor, .h = filter, .x = x }, y);
}

/// `decimate`'s output length for `n` inputs and `m` taps.
pub fn outputs(n: usize, m: usize, factor: usize) usize {
    if (n == 0) return 0;
    return (n + m - 1 + factor - 1) / factor;
}

fn Decimate(comptime T: type) type {
    return struct {
        factor: usize,
        h: []const T,
        x: ConstStrided(T),

        pub fn at(d: @This(), k: usize) T {
            const m = d.h.len;
            const t = k * d.factor;
            // x[j] h[t - j] for j over x's span under the filter, rising
            const lo = if (t + 1 >= m) t + 1 - m else 0;
            const hi = @min(t + 1, d.x.n);
            var s: T = 0;
            var j = lo;
            while (j < hi) : (j += 1) s = s + d.x.get(j) * d.h[t - j];
            return s;
        }
    };
}

fn checkFloat(comptime T: type) void {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.dsp: " ++ @typeName(T) ++ " is not a float type");
}
