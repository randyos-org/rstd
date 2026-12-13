//! PocketFFT's `cmplx` operations (`pocketfft_hdronly.h`, cpp branch,
//! commit 4d865cba, BSD-3, LICENSE), in its operation order so the bits
//! follow from the source. `T` is a float or a vector of them, a transform
//! per lane (`cmplx<vtype_t<T>>`); scalars and twiddles splat to every lane.

const std = @import("std");

pub fn C(comptime T: type) type {
    return std.math.Complex(T);
}

/// The float of `T`: itself, or a vector's element.
pub fn Scalar(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .vector => |v| v.child,
        else => T,
    };
}

/// `C(T)` values at `Scalar(T)`'s alignment: a vector's lanes gathered
/// into a float buffer.
pub fn Slice(comptime T: type) type {
    return []align(@alignOf(Scalar(T))) C(T);
}

pub fn Ptr(comptime T: type) type {
    return [*]align(@alignOf(Scalar(T))) C(T);
}

pub fn ConstPtr(comptime T: type) type {
    return [*]align(@alignOf(Scalar(T))) const C(T);
}

/// `x` in every lane of `T`.
pub inline fn splat(comptime T: type, x: Scalar(T)) T {
    return if (@typeInfo(T) == .vector) @splat(x) else x;
}

pub inline fn add(comptime T: type, a: C(T), b: C(T)) C(T) {
    return .{ .re = a.re + b.re, .im = a.im + b.im };
}

pub inline fn sub(comptime T: type, a: C(T), b: C(T)) C(T) {
    return .{ .re = a.re - b.re, .im = a.im - b.im };
}

pub inline fn scale(comptime T: type, a: C(T), s: Scalar(T)) C(T) {
    const v = splat(T, s);
    return .{ .re = a.re * v, .im = a.im * v };
}

/// `special_mul`: `a conj(w)` forward, `a w` backward.
pub inline fn twiddle(comptime T: type, comptime fwd: bool, a: C(T), w: C(Scalar(T))) C(T) {
    const wr = splat(T, w.re);
    const wi = splat(T, w.im);
    return if (fwd)
        .{ .re = a.re * wr + a.im * wi, .im = a.im * wr - a.re * wi }
    else
        .{ .re = a.re * wr - a.im * wi, .im = a.re * wi + a.im * wr };
}

/// `ROTX90`: `-i a` forward, `i a` backward.
pub inline fn rot90(comptime T: type, comptime fwd: bool, a: C(T)) C(T) {
    return if (fwd) .{ .re = a.im, .im = -a.re } else .{ .re = -a.im, .im = a.re };
}

const hsqt2 = 0.707106781186547524400844362104849;

/// `ROTX45`.
pub inline fn rot45(comptime T: type, comptime fwd: bool, a: C(T)) C(T) {
    const h = splat(T, hsqt2);
    return if (fwd) .{ .re = h * (a.re + a.im), .im = h * (a.im - a.re) } else .{ .re = h * (a.re - a.im), .im = h * (a.im + a.re) };
}

/// `ROTX135`.
pub inline fn rot135(comptime T: type, comptime fwd: bool, a: C(T)) C(T) {
    const h = splat(T, hsqt2);
    return if (fwd) .{ .re = h * (a.im - a.re), .im = h * (-a.re - a.im) } else .{ .re = h * (-a.re - a.im), .im = h * (a.re - a.im) };
}
