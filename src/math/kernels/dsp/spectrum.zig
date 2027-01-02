//! Spectra (#1182): squared magnitudes, decibels, and split and
//! interleaved complex, vDSP's `zvmags`, `vdbcon`, `ctoz` and `ztoc`, over
//! `kernels.elementwise`' drivers.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const map = @import("../elementwise/map.zig");

const Io = std.Io;
const Complex = std.math.Complex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

pub const Error = map.Error;

/// `toDecibels`' factor: power (`10·log10`, vDSP's flag 0) or amplitude
/// (`20·log10`, flag 1).
pub const DecibelScale = enum { power, amplitude };

/// `|x|² = re² + im²` of complex `x`, a power spectrum (Julia's `abs2`).
pub fn absSquared(io: Io, comptime T: type, x: ConstStrided(Complex(T)), y: Strided(T)) Error!void {
    comptime checkFloat(T);
    return map.each(io, Complex(T), T, AbsSquared(T){}, x, y);
}

/// `10·log10(x / reference)` (`.power`) or `20·log10(x / reference)`
/// (`.amplitude`): `-inf` at 0, NaN below. `y` may be `x`.
pub fn toDecibels(io: Io, comptime T: type, scale: DecibelScale, reference: T, x: ConstStrided(T), y: Strided(T)) Error!void {
    comptime checkFloat(T);
    const k: T = switch (scale) {
        .power => 10,
        .amplitude => 20,
    };
    return map.each(io, T, T, Decibels(T){ .k = k, .reference = reference }, x, y);
}

/// Interleaved `z` into its real and imaginary parts.
pub fn splitComplex(io: Io, comptime T: type, z: ConstStrided(Complex(T)), re: Strided(T), im: Strided(T)) Error!void {
    comptime checkFloat(T);
    try z.sameLength(im);
    try map.each(io, Complex(T), T, Part(T, .re){}, z, re);
    try map.each(io, Complex(T), T, Part(T, .im){}, z, im);
}

/// Real and imaginary parts into interleaved `z`.
pub fn joinComplex(io: Io, comptime T: type, re: ConstStrided(T), im: ConstStrided(T), z: Strided(Complex(T))) Error!void {
    comptime checkFloat(T);
    try re.sameLength(im);
    try re.sameLength(z);
    return map.generate(io, Complex(T), Join(T){ .re = re, .im = im }, z);
}

fn AbsSquared(comptime T: type) type {
    return struct {
        pub fn one(_: @This(), v: Complex(T)) T {
            return v.re * v.re + v.im * v.im;
        }
    };
}

fn Decibels(comptime T: type) type {
    return struct {
        k: T,
        reference: T,

        pub fn one(d: @This(), v: T) T {
            return d.k * @log10(v / d.reference);
        }

        pub fn vector(d: @This(), comptime L: comptime_int, v: @Vector(L, T)) @Vector(L, T) {
            const k: @Vector(L, T) = @splat(d.k);
            const r: @Vector(L, T) = @splat(d.reference);
            const l: @Vector(L, T) = @log10(v / r);
            return k * l;
        }
    };
}

fn Part(comptime T: type, comptime field: enum { re, im }) type {
    return struct {
        pub fn one(_: @This(), v: Complex(T)) T {
            return @field(v, @tagName(field));
        }
    };
}

fn Join(comptime T: type) type {
    return struct {
        re: ConstStrided(T),
        im: ConstStrided(T),

        pub fn at(j: @This(), i: usize) Complex(T) {
            return .init(j.re.get(i), j.im.get(i));
        }
    };
}

fn checkFloat(comptime T: type) void {
    if (T != f32 and T != f64) @compileError("rstd.math.kernels.dsp: " ++ @typeName(T) ++ " is not f32 or f64");
}
