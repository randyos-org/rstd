//! Whole-signal convolution and correlation, allocating (#1191), over
//! `kernels.dsp.convolve` and `correlate`; `convolve.zig`'s `Convolver` is
//! the streaming form.

const std = @import("std");
const dsp = @import("../kernels/dsp/__root__.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const ConvolutionMode = dsp.ConvolutionMode;
pub const ConvolveError = Allocator.Error || error{ EmptyInput, Canceled };

/// The `*With` functions' options; each default is the plain function's.
pub const ConvolveOptions = struct { mode: ConvolutionMode = .full };

/// The full convolution of `x` and `h`, `n + m − 1` points the caller owns
/// (SciPy's `signal.convolve`, NumPy's `convolve`); real or complex.
pub fn convolve(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T) ConvolveError![]T {
    return convolveWith(allocator, io, T, x, h, .{});
}

/// `convolve`, cut by `options.mode` as NumPy's `convolve`.
pub fn convolveWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T, options: ConvolveOptions) ConvolveError![]T {
    return run(allocator, io, T, false, x, h, options.mode);
}

/// The full cross-correlation `Σ x[j + k] conj(h[j])`, `n + m − 1` points
/// the caller owns (SciPy's `signal.correlate`; NumPy's `correlate`
/// defaults to `valid`); real or complex.
pub fn correlate(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T) ConvolveError![]T {
    return correlateWith(allocator, io, T, x, h, .{});
}

/// `correlate`, cut by `options.mode` as NumPy's `correlate`.
pub fn correlateWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T, options: ConvolveOptions) ConvolveError![]T {
    return run(allocator, io, T, true, x, h, options.mode);
}

fn run(allocator: Allocator, io: Io, comptime T: type, comptime corr: bool, x: []const T, h: []const T, mode: ConvolutionMode) ConvolveError![]T {
    if (x.len == 0 or h.len == 0) return error.EmptyInput;
    const y = try allocator.alloc(T, dsp.convolutionLength(mode, x.len, h.len));
    errdefer allocator.free(y);
    const f = if (corr) dsp.correlate else dsp.convolve;
    f(io, T, mode, .of(x), .of(h), .of(y)) catch |e| switch (e) {
        error.Canceled => |c| return c,
        // the lengths are checked above
        error.EmptyInput, error.LengthMismatch => unreachable,
    };
    return y;
}
