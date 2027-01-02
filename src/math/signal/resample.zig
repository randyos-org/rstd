//! Rational resampling (#1198): SciPy 1.18.1's `resample_poly` with its
//! defaults (`scipy/signal/_signaltools.py`), over `kernels.dsp.upfirdn`.
//! The low-pass is `firwin`'s window method (`_fir_filter_design.py`),
//! kept private while public filter design is undecided.

const std = @import("std");
const rstd = @import("rstd");
const dsp = rstd.math.kernels.dsp;
const scalar = @import("../scalar.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const ResampleError = Allocator.Error || error{ ZeroFactor, Canceled };

/// `resample_poly`'s Kaiser shape.
const kaiser_beta = 5.0;

/// `x` resampled by `up / down`, `ceil(n·up / down)` samples the caller
/// owns: `up` and `down` reduced by their gcd, the low-pass
/// `firwin(2·half + 1, 1 / max(up, down), window=('kaiser', 5.0))` with
/// `half = 10·max(up, down)`, times `up`, zero-padded so the outputs land on
/// the input's centres, `upfirdn`, and the samples kept; zeros past the
/// ends (`padtype='constant'`). `up == down` copies `x`.
pub fn resample(allocator: Allocator, io: Io, comptime T: type, x: []const T, up_in: usize, down_in: usize) ResampleError![]T {
    if (up_in == 0 or down_in == 0) return error.ZeroFactor;
    const g = std.math.gcd(up_in, down_in);
    const up = up_in / g;
    const down = down_in / g;
    if (up == down) return allocator.dupe(T, x);
    const n_out = (x.len * up + down - 1) / down;
    const out = try allocator.alloc(T, n_out);
    errdefer allocator.free(out);
    if (x.len == 0) return out;
    const max_rate = @max(up, down);
    const half = 10 * max_rate;
    const pre = down - half % down;
    const pre_remove = (half + pre) / down;
    var post: usize = 0;
    const taps = 2 * half + 1;
    while (dsp.upfirdnOutputs(x.len, taps + pre + post, up, down) < n_out + pre_remove) post += 1;
    const h = try allocator.alloc(T, pre + taps + post);
    defer allocator.free(h);
    @memset(h, 0);
    lowpass(T, h[pre..][0..taps], max_rate, @floatFromInt(up));
    const full = try allocator.alloc(T, dsp.upfirdnOutputs(x.len, h.len, up, down));
    defer allocator.free(full);
    dsp.upfirdn(io, T, up, down, h, .of(x), .of(full)) catch |e| switch (e) {
        error.Canceled => |c| return c,
        // checked or built above
        error.ZeroFactor, error.EmptyFilter, error.LengthMismatch => unreachable,
    };
    @memcpy(out, full[pre_remove..][0..n_out]);
    return out;
}

/// `firwin(h.len, 1 / rate, window=('kaiser', 5.0))` times `gain`: the
/// ideal low-pass `fc·sinc(fc·m)` about the centre, windowed, scaled to
/// unit gain at 0 (`scale=True`), in `f64` or wider, then rounded to `T`
/// and multiplied by `gain` there, as SciPy does.
fn lowpass(comptime T: type, h: []T, rate: usize, gain: T) void {
    const W = if (@bitSizeOf(T) < 64) f64 else T;
    // the window first, in place
    dsp.window(T, h, .{ .kaiser = kaiser_beta }, .symmetric) catch unreachable;
    const alpha = 0.5 * @as(W, @floatFromInt(h.len - 1));
    const fc = 1 / @as(W, @floatFromInt(rate));
    var sum: W = 0;
    for (h, 0..) |v, i| sum += tap(W, fc, @as(W, @floatFromInt(i)) - alpha, v);
    for (h, 0..) |*v, i| {
        const t: T = @floatCast(tap(W, fc, @as(W, @floatFromInt(i)) - alpha, v.*) / sum);
        v.* = t * gain;
    }
}

/// `fc·sinc(fc·m)` windowed by `w`.
fn tap(comptime W: type, fc: W, m: W, w: anytype) W {
    return fc * sinc(W, fc * m) * @as(W, w);
}

/// `sin(πx) / (πx)`, 1 at 0 (NumPy's `sinc`).
fn sinc(comptime W: type, x: W) W {
    if (x == 0) return 1;
    const y = std.math.pi * x;
    return scalar.sin(y) / y;
}
