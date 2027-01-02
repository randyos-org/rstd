//! Whole-signal convolution and correlation, allocating (#1191): direct
//! sums through `kernels.dsp.convolve` and `correlate`, or past a size the
//! FFT's overlap-add (`fft_convolution.zig`, #1189); `convolve.zig`'s
//! `Convolver` is the streaming form.

const std = @import("std");
const rstd = @import("rstd");
const dsp = rstd.math.kernels.dsp;
const fft_convolution = @import("fft_convolution.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const ConvolutionMode = dsp.ConvolutionMode;
pub const ConvolveError = Allocator.Error || error{ EmptyInput, Canceled };

/// The `*With` functions' options; each default is the plain function's.
pub const ConvolveOptions = struct { mode: ConvolutionMode = .full };

/// The full convolution of `x` and `h`, `n + m − 1` points the caller owns
/// (SciPy's `signal.convolve`, NumPy's `convolve`); real or complex. Direct
/// sums, or for f32 and f64 operands past `fft_min` the FFT's, as SciPy's
/// `method="auto"`: each point's error is then about `log2(n + m) eps`
/// times `‖x‖ ‖h‖` rather than its own terms', so a small output beside
/// large ones loses relative accuracy.
pub fn convolve(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T) ConvolveError![]T {
    return convolveWith(allocator, io, T, x, h, .{});
}

/// `convolve`, cut by `options.mode` as NumPy's `convolve`.
pub fn convolveWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T, options: ConvolveOptions) ConvolveError![]T {
    return run(allocator, io, T, false, x, h, options.mode);
}

/// The full cross-correlation `Σ x[j + k] conj(h[j])`, `n + m − 1` points
/// the caller owns (SciPy's `signal.correlate`; NumPy's `correlate`
/// defaults to `valid`); real or complex, by the FFT past a size as
/// `convolve`.
pub fn correlate(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T) ConvolveError![]T {
    return correlateWith(allocator, io, T, x, h, .{});
}

/// `correlate`, cut by `options.mode` as NumPy's `correlate`.
pub fn correlateWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, h: []const T, options: ConvolveOptions) ConvolveError![]T {
    return run(allocator, io, T, true, x, h, options.mode);
}

/// The FFT path runs where the direct sums' work, `out` outputs of up to
/// `min(n, m)` terms, is at least `fft_min` times `n + m`, the FFT's, about
/// constant per point: in full mode, from a shorter operand of 16. On the
/// Intel Mac (Haswell, one thread, `n` 1000 and 20000) the FFT ran 1.7 to
/// 3.5 times the direct sums' rate at 16, real and complex, and 0.9 to 1.7
/// at 8.
pub const fft_min = 16;

/// Whether the FFT path runs for `n` and `m` points and `out` outputs: by
/// size only, so the bits do not depend on the worker count.
pub fn fftWanted(comptime T: type, n: usize, m: usize, out: usize) bool {
    if (comptime !fft_convolution.takes(T)) return false;
    return out *| @min(n, m) >= fft_min *| (n + m);
}

fn run(allocator: Allocator, io: Io, comptime T: type, comptime corr: bool, x: []const T, h: []const T, mode: ConvolutionMode) ConvolveError![]T {
    if (x.len == 0 or h.len == 0) return error.EmptyInput;
    const y = try allocator.alloc(T, dsp.convolutionLength(mode, x.len, h.len));
    errdefer allocator.free(y);
    if (comptime fft_convolution.takes(T)) if (fftWanted(T, x.len, h.len, y.len)) {
        if (try viaFft(allocator, T, corr, x, h, mode, y)) return y;
    };
    const f = if (corr) dsp.correlate else dsp.convolve;
    f(io, T, mode, .of(x), .of(h), .of(y)) catch |e| switch (e) {
        error.Canceled => |c| return c,
        // the lengths are checked above
        error.EmptyInput, error.LengthMismatch => unreachable,
    };
    return y;
}

/// `mode`'s window of the FFT's full result into `y`; false where the
/// transform would be too long.
fn viaFft(allocator: Allocator, comptime T: type, corr: bool, x: []const T, h: []const T, mode: ConvolutionMode, y: []T) Allocator.Error!bool {
    if (mode == .full) return fft_convolution.full(allocator, T, corr, x, h, y);
    const whole = try allocator.alloc(T, x.len + h.len - 1);
    defer allocator.free(whole);
    if (!try fft_convolution.full(allocator, T, corr, x, h, whole)) return false;
    @memcpy(y, whole[dsp.convolutionStart(mode, corr, x.len, h.len)..][0..y.len]);
    return true;
}
