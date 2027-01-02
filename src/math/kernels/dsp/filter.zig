//! Filters: cascaded biquads, SciPy's `sosfilt` (#1186), and SciPy's
//! `upfirdn` (#1198), FIR decimation its case without upsampling.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const map = @import("../elementwise/map.zig");

const Io = std.Io;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const BiquadError = strided.LengthError;
pub const DecimateError = map.Error || error{ ZeroFactor, EmptyFilter };
pub const UpfirdnError = DecimateError;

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
/// outputs.
pub fn decimate(io: Io, comptime T: type, factor: usize, filter: []const T, x: ConstStrided(T), y: Strided(T)) DecimateError!void {
    return upfirdn(io, T, 1, factor, filter, x, y);
}

/// `decimate`'s output length for `n` inputs and `m` taps.
pub fn outputs(n: usize, m: usize, factor: usize) usize {
    return upfirdnOutputs(n, m, 1, factor);
}

/// `x` upsampled by `up` (`up − 1` zeros after each sample), filtered by
/// `filter`, every `down`th sample kept: SciPy's `upfirdn(filter, x, up,
/// down)`, `y[k] = Σ x[j] h[k·down − j·up]`, each sum in its order
/// (`scipy/signal/_upfirdn_apply.pyx`, v1.18.1: `x`'s index rising).
/// Threaded over the outputs.
pub fn upfirdn(io: Io, comptime T: type, up: usize, down: usize, filter: []const T, x: ConstStrided(T), y: Strided(T)) UpfirdnError!void {
    comptime checkFloat(T);
    if (up == 0 or down == 0) return error.ZeroFactor;
    if (filter.len == 0) return error.EmptyFilter;
    if (y.n != upfirdnOutputs(x.n, filter.len, up, down)) return error.LengthMismatch;
    return map.generate(io, T, UpFirDn(T){ .up = up, .down = down, .h = filter, .x = x }, y);
}

/// `upfirdn`'s output length, `ceil(((n − 1)·up + m) / down)` (SciPy's
/// `_output_len`), for `n` inputs and `m` taps.
pub fn upfirdnOutputs(n: usize, m: usize, up: usize, down: usize) usize {
    if (n == 0) return 0;
    return ((n - 1) * up + m - 1) / down + 1;
}

fn UpFirDn(comptime T: type) type {
    return struct {
        up: usize,
        down: usize,
        h: []const T,
        x: ConstStrided(T),

        pub fn at(d: @This(), k: usize) T {
            const m = d.h.len;
            const t = k * d.down;
            // x[j] h[t - j·up] for 0 <= t - j·up < m, j rising
            const lo = if (t + 1 > m) (t + 1 - m + d.up - 1) / d.up else 0;
            const hi = @min(t / d.up + 1, d.x.n);
            var s: T = 0;
            var j = lo;
            while (j < hi) : (j += 1) s = s + d.x.get(j) * d.h[t - j * d.up];
            return s;
        }
    };
}

fn checkFloat(comptime T: type) void {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.dsp: " ++ @typeName(T) ++ " is not a float type");
}
