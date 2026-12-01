//! Direct convolution and correlation (#1188), NumPy 2.3.5's semantics
//! (`numpy/_core/numeric.py`'s `convolve` and `correlate`, and
//! `multiarraymodule.c`'s `_pyarray_correlate` for the windows): each output
//! a direct sum, threaded over the outputs.

const std = @import("std");
const types = @import("../blas/types.zig");
const strided = @import("../blas/strided.zig");
const map = @import("../elementwise/map.zig");

const Io = std.Io;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const ConvolveError = map.Error || error{EmptyInput};

/// Which part of the full result to keep: all `n + m − 1` points, the
/// `max(n, m)` central ones, or the `max − min + 1` where the operands
/// overlap fully.
pub const ConvolutionMode = enum { full, same, valid };

/// The output length of `mode` for operands of `n` and `m` points.
pub fn convolutionLength(mode: ConvolutionMode, n: usize, m: usize) usize {
    if (n == 0 or m == 0) return 0;
    return switch (mode) {
        .full => n + m - 1,
        .same => @max(n, m),
        .valid => @max(n, m) - @min(n, m) + 1,
    };
}

/// `Σ x[j] h[k − j]` (NumPy's `convolve`), cut by `mode`: `same` from
/// `floor((min − 1) / 2)`, `valid` from `min − 1`. Real or complex.
pub fn convolve(io: Io, comptime T: type, mode: ConvolutionMode, x: ConstStrided(T), h: ConstStrided(T), y: Strided(T)) ConvolveError!void {
    const off = try check(mode, x.n, h.n, y.n);
    return map.generate(io, T, Direct(T, false){ .x = x, .h = h, .offset = off }, y);
}

/// `Σ x[j + k] conj(h[j])` (NumPy's `correlate`): the full sequence of
/// `convolve(x, reverse(conj(h)))`, cut by `mode` as `convolve` does,
/// except that NumPy's `same` window starts at `floor(min / 2)` where `h`
/// is the longer.
pub fn correlate(io: Io, comptime T: type, mode: ConvolutionMode, x: ConstStrided(T), h: ConstStrided(T), y: Strided(T)) ConvolveError!void {
    var off = try check(mode, x.n, h.n, y.n);
    if (mode == .same and x.n < h.n) off = x.n / 2;
    return map.generate(io, T, Direct(T, true){ .x = x, .h = h, .offset = off }, y);
}

/// The window's offset into the full result, after the length checks.
fn check(mode: ConvolutionMode, n: usize, m: usize, len: usize) ConvolveError!usize {
    if (n == 0 or m == 0) return error.EmptyInput;
    if (len != convolutionLength(mode, n, m)) return error.LengthMismatch;
    const s = @min(n, m);
    return switch (mode) {
        .full => 0,
        .same => (s - 1) / 2,
        .valid => s - 1,
    };
}

/// Point `offset + k` of the full convolution of `x` with `h`, or with
/// `reverse(conj(h))` for a correlation, summed in rising `x` order.
fn Direct(comptime T: type, comptime corr: bool) type {
    return struct {
        x: ConstStrided(T),
        h: ConstStrided(T),
        offset: usize,

        pub fn at(d: @This(), k: usize) T {
            const n = d.x.n;
            const m = d.h.n;
            const t = d.offset + k;
            const lo = if (t + 1 >= m) t + 1 - m else 0;
            const hi = @min(t + 1, n);
            var s: T = if (comptime isComplex(T)) .init(0, 0) else 0;
            var j = lo;
            while (j < hi) : (j += 1) {
                const g = if (corr) tap(d.h.get(m - 1 - (t - j))) else d.h.get(t - j);
                s = if (comptime isComplex(T)) s.add(d.x.get(j).mul(g)) else s + d.x.get(j) * g;
            }
            return s;
        }

        fn tap(v: T) T {
            return if (comptime isComplex(T)) v.conjugate() else v;
        }
    };
}
