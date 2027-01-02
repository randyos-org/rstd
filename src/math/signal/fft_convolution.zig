//! Whole-signal convolution through `kernels.fft`'s real plans (#1189):
//! overlap-add (SciPy's `oaconvolve`) in pffft's unordered spectra, the
//! shorter operand transformed once; a complex operand as its real and
//! imaginary parts, four real products. Serial, so the bits do not depend
//! on the worker count.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const types = rstd.math.kernels.blas.types;

const Allocator = std.mem.Allocator;
const Float = types.Float;
const isComplex = types.isComplex;

/// Whether `T` takes this path: f32 and f64, real or complex (pffft's).
pub fn takes(comptime T: type) bool {
    const R = Float(T);
    return R == f32 or R == f64;
}

/// pffft's largest real size (`pffft/__root__.zig`'s `validSize`).
const size_max = 1 << 26;

/// The smallest of pffft's real sizes, `32 2^a 3^b 5^c`, at least `k`;
/// null past `size_max`.
pub fn realSize(k: usize) ?usize {
    var best: ?usize = null;
    var f5: usize = 32;
    while (f5 <= size_max) : (f5 *= 5) {
        var f3 = f5;
        while (f3 <= size_max) : (f3 *= 3) {
            var s = f3;
            while (s < k) s *= 2;
            if (s <= size_max and (best == null or s < best.?)) best = s;
        }
    }
    return best;
}

/// One operand as read: reversed and conjugated for a correlation's `h`.
fn Operand(comptime T: type) type {
    return struct {
        data: []const T,
        flip: bool,

        /// Element `k`'s real part, or with `im` its imaginary part.
        fn part(o: @This(), k: usize, im: bool) Float(T) {
            const v = o.data[if (o.flip) o.data.len - 1 - k else k];
            if (comptime !isComplex(T)) return v;
            return if (!im) v.re else if (o.flip) -v.im else v.im;
        }
    };
}

/// The full convolution of `x` with `h`, or with `corr` of `x` with
/// `reverse(conj(h))`, into `y` (`x.len + h.len − 1` points, both nonzero);
/// false, for the direct sums, past `size_max` or where pffft declines.
pub fn full(allocator: Allocator, comptime T: type, corr: bool, x: []const T, h: []const T, y: []T) Allocator.Error!bool {
    comptime std.debug.assert(takes(T));
    const R = Float(T);
    const P = if (comptime isComplex(T)) 2 else 1;
    const g: Operand(T) = .{ .data = h, .flip = corr };
    const xo: Operand(T) = .{ .data = x, .flip = false };
    // the shorter operand is the filter (convolution commutes)
    const filter = if (x.len >= h.len) g else xo;
    const stream = if (x.len >= h.len) xo else g;
    const m = filter.data.len;
    const n = stream.data.len;
    const len = n + m - 1;
    // blocks of about 7 m, or one block when the whole result is shorter
    const size = realSize(@min(len, 8 * m)) orelse return false;
    const block = size - m + 1;
    var plan = fft.RealPlan(R).init(allocator, size) catch |e| switch (e) {
        error.OutOfMemory => |o| return o,
        error.ZeroLength, error.NotImplemented => return false,
    };
    defer plan.deinit(allocator);
    const buf = try allocator.alignedAlloc(R, .@"32", 3 * P * size + plan.scratchLen());
    defer allocator.free(buf);
    const spec_h = buf[0 .. P * size];
    const spec_x = buf[P * size ..][0 .. P * size];
    const acc = buf[2 * P * size ..][0 .. P * size];
    const scratch = buf[3 * P * size ..];
    for (0..P) |p| {
        const pad = spec_h[p * size ..][0..size];
        for (pad[0..m], 0..) |*v, k| v.* = filter.part(k, p == 1);
        @memset(pad[m..], 0);
        // a size pffft cannot take shows here; the plan then serves every call
        plan.forwardUnordered(pad, pad, scratch) catch return false;
    }
    if (comptime isComplex(T)) @memset(y, .init(0, 0)) else @memset(y, 0);
    const s = 1 / @as(R, @floatFromInt(size));
    var start: usize = 0;
    while (start < n) : (start += block) {
        const b = @min(block, n - start);
        for (0..P) |p| {
            const blk = spec_x[p * size ..][0..size];
            for (blk[0..b], 0..) |*v, k| v.* = stream.part(start + k, p == 1);
            @memset(blk[b..], 0);
            plan.forwardUnordered(blk, blk, scratch) catch unreachable;
        }
        @memset(acc, 0);
        const xr = spec_x[0..size];
        const hr = spec_h[0..size];
        const re = acc[0..size];
        plan.convolveAccumulate(re, xr, hr, s) catch unreachable;
        if (comptime isComplex(T)) {
            const xi = spec_x[size..];
            const hi = spec_h[size..];
            const im = acc[size..];
            plan.convolveAccumulate(re, xi, hi, -s) catch unreachable;
            plan.convolveAccumulate(im, xr, hi, s) catch unreachable;
            plan.convolveAccumulate(im, xi, hr, s) catch unreachable;
        }
        for (0..P) |p| plan.backwardUnordered(acc[p * size ..][0..size], acc[p * size ..][0..size], scratch) catch unreachable;
        const out = @min(b + m - 1, len - start);
        for (y[start..][0..out], 0..) |*v, k| {
            if (comptime isComplex(T)) {
                v.re += acc[k];
                v.im += acc[size + k];
            } else v.* += acc[k];
        }
    }
    return true;
}
