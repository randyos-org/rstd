//! `rstd.math.kernels.elementwise` (`../../design.md`, #614): functions over
//! arrays, MKL's VM and Accelerate's vForce. One input: `y[i] = f(x[i])`,
//! `y` may be `x`; two: `z[i] = f(x[i], y[i])`, `z` may be either. The
//! transcendental functions are Zig's builtins or `std.math`'s, with the
//! accuracy of Zig's `std.math` (musl's algorithms) on every lane; the
//! arithmetic, `sqrt`, `reciprocal`, `abs` and the roundings are exact
//! (correctly rounded). Real floats, and complex for the arithmetic, `abs`,
//! `angle`, `conjugate` and `exp` (#1175). The `*With` forms take an
//! `Accuracy`: `.high` is the plain function, `.low` a vector polynomial
//! within the bound each states (#1255).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const strided = rstd.math.kernels.blas.strided;
const map = @import("map.zig");
const accuracy = @import("accuracy.zig");
const low = @import("low/util.zig");
const low_exp = @import("low/exp.zig");
const low_exp2 = @import("low/exp2.zig");
const low_expm1 = @import("low/expm1.zig");
const low_log = @import("low/log.zig");
const low_log2 = @import("low/log2.zig");
const low_log10 = @import("low/log10.zig");
const low_log1p = @import("low/log1p.zig");
const low_sin = @import("low/sin.zig");
const low_cos = @import("low/cos.zig");
const low_sinh = @import("low/sinh.zig");
const low_cosh = @import("low/cosh.zig");
const low_tanh = @import("low/tanh.zig");
const low_asinh = @import("low/asinh.zig");
const low_acosh = @import("low/acosh.zig");
const low_atanh = @import("low/atanh.zig");
const low_asin = @import("low/asin.zig");
const low_acos = @import("low/acos.zig");
const low_atan = @import("low/atan.zig");
const low_atan2 = @import("low/atan2.zig");
const low_hypot = @import("low/hypot.zig");
const low_pow = @import("low/pow.zig");
const low_sincos = @import("low/sincos.zig");
const low_tan = @import("low/tan.zig");

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

/// A length mismatch between the views, or cancellation.
pub const Error = map.Error;

/// The `*With` forms' algorithm: `.high`, the plain function's; `.low`, a
/// vector polynomial.
pub const Accuracy = accuracy.Accuracy;

/// `x + y`, correctly rounded.
pub fn add(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    return map.binary(io, T, .add, x, y, z);
}

/// `x − y`, correctly rounded.
pub fn sub(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    return map.binary(io, T, .sub, x, y, z);
}

/// `x · y`, correctly rounded for reals; complex as `std.math.Complex.mul`.
pub fn mul(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    return map.binary(io, T, .mul, x, y, z);
}

/// `x / y`, correctly rounded for reals; complex as `std.math.Complex.div`.
pub fn div(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    return map.binary(io, T, .div, x, y, z);
}

/// `√x`, correctly rounded.
pub fn sqrt(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .sqrt, x, y);
}

/// `eˣ`, as `@exp`; complex as `std.math.complex.exp` (musl's `cexp`).
pub fn exp(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return map.unary(io, T, .exp, x, y);
}

/// `exp` by `acc`: `.low` is Arm's vector polynomial (`low/exp.zig`),
/// within 1.99 ulp (`f32`) and 2.4 ulp (`f64`).
pub fn expWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_exp.Exp(T){}, x, y);
    return exp(io, T, x, y);
}

/// `2ˣ`, as `@exp2`.
pub fn exp2(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .exp2, x, y);
}

/// `exp2` by `acc`: `.low` is Arm's vector polynomial (`low/exp2.zig`),
/// within 1.99 ulp (`f32`) and 1.65 ulp (`f64`).
pub fn exp2With(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_exp2.Exp2(T){}, x, y);
    return exp2(io, T, x, y);
}

/// `ln x`, as `@log`.
pub fn log(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .log, x, y);
}

/// `log` by `acc`: `.low` is Arm's vector polynomial (`low/log.zig`),
/// within 3.35 ulp (`f32`) and 2.17 ulp (`f64`).
pub fn logWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_log.Log(T){}, x, y);
    return log(io, T, x, y);
}

/// `log₂ x`, as `@log2`.
pub fn log2(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .log2, x, y);
}

/// `log2` by `acc`: `.low` is Arm's vector polynomial (`low/log2.zig`),
/// within 2.49 ulp (`f32`) and 2.59 ulp (`f64`).
pub fn log2With(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_log2.Log2(T){}, x, y);
    return log2(io, T, x, y);
}

/// `log₁₀ x`, as `@log10`.
pub fn log10(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .log10, x, y);
}

/// `log10` by `acc`: `.low` is Arm's vector polynomial (`low/log10.zig`),
/// within 3.31 ulp (`f32`) and 2.47 ulp (`f64`).
pub fn log10With(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_log10.Log10(T){}, x, y);
    return log10(io, T, x, y);
}

/// `sin x`, as `@sin`.
pub fn sin(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .sin, x, y);
}

/// `sin` by `acc`: `.low` is Arm's vector polynomial (`low/sin.zig`),
/// within 1.92 ulp (`f32`) and 3.23 ulp (`f64`).
pub fn sinWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_sin.Sin(T){}, x, y);
    return sin(io, T, x, y);
}

/// `cos x`, as `@cos`.
pub fn cos(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .cos, x, y);
}

/// `cos` by `acc`: `.low` is Arm's vector polynomial (`low/cos.zig`),
/// within 2.19 ulp (`f32`) and 3.28 ulp (`f64`).
pub fn cosWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_cos.Cos(T){}, x, y);
    return cos(io, T, x, y);
}

/// `tan x`, as `@tan`.
pub fn tan(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .tan, x, y);
}

/// `tan` by `acc`: `.low` is Arm's vector polynomial (`low/tan.zig`),
/// within 3.46 ulp (`f32`) and 3.49 ulp (`f64`).
pub fn tanWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_tan.Tan(T){}, x, y);
    return tan(io, T, x, y);
}

/// `|x|`, exact; complex: the modulus by `std.math.hypot`, without overflow.
pub fn abs(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(Float(T))) Error!void {
    return map.unary(io, T, .abs, x, y);
}

/// `⌊x⌋`, exact.
pub fn floor(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .floor, x, y);
}

/// `⌈x⌉`, exact.
pub fn ceil(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .ceil, x, y);
}

/// `x` rounded toward zero, exact.
pub fn trunc(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .trunc, x, y);
}

/// `x` rounded to nearest, ties away from zero (Fortran's `ANINT`), exact.
pub fn round(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .round, x, y);
}

/// `1/√x`, as `1 / @sqrt(x)`: two roundings.
pub fn inverseSqrt(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .inverseSqrt, x, y);
}

/// `1/x`, correctly rounded.
pub fn reciprocal(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .reciprocal, x, y);
}

/// `∛x`, as `std.math.cbrt` (musl's), element by element.
pub fn cbrt(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .cbrt, x, y);
}

/// `√(x² + y²)` without overflow, as `std.math.hypot`, element by element.
pub fn hypot(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.elementwise.hypot: real only");
    return map.binary(io, T, .hypot, x, y, z);
}

/// `hypot` by `acc`: `.low` is Arm's vector kernel (`low/hypot.zig`),
/// within 1.21 ulp.
pub fn hypotWith(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.eachPair(io, T, low_hypot.Hypot(T){}, x, y, z);
    return hypot(io, T, x, y, z);
}

/// `eˣ − 1`, accurate near 0, as `std.math.expm1` (musl's).
pub fn expm1(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .expm1, x, y);
}

/// `expm1` by `acc`: `.low` is Arm's vector polynomial (`low/expm1.zig`),
/// within 1.63 ulp (`f32`) and 2.06 ulp (`f64`).
pub fn expm1With(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_expm1.Expm1(T){}, x, y);
    return expm1(io, T, x, y);
}

/// `ln(1 + x)`, accurate near 0, as `std.math.log1p` (musl's).
pub fn log1p(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .log1p, x, y);
}

/// `log1p` by `acc`: `.low` is Arm's vector polynomial (`low/log1p.zig`),
/// within 1.70 ulp (`f32`) and 2.45 ulp (`f64`).
pub fn log1pWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_log1p.Log1p(T){}, x, y);
    return log1p(io, T, x, y);
}

/// `xʸ`, as `std.math.pow`, with its special cases (C99's `pow`).
pub fn pow(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T)) Error!void {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.elementwise.pow: real only");
    return map.binary(io, T, .pow, x, y, z);
}

/// `pow` by `acc`: `.low` is Arm's vector polynomial (`low/pow.zig`),
/// within 2.58 ulp (`f32`) and 1.05 ulp (`f64`).
pub fn powWith(io: Io, comptime T: type, x: ConstStrided(T), y: ConstStrided(T), z: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.eachPair(io, T, low_pow.Pow(T){}, x, y, z);
    return pow(io, T, x, y, z);
}

/// `xᵇ` for one exponent `b`, as `pow`.
pub fn powScalar(io: Io, comptime T: type, b: T, x: ConstStrided(T), y: Strided(T)) Error!void {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.elementwise.powScalar: real only");
    return map.withScalar(io, T, .pow, b, x, y);
}

/// `powScalar` by `acc`: `.low` is `powWith`'s, with its bits.
pub fn powScalarWith(io: Io, comptime T: type, b: T, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_pow.PowScalar(T){ .b = b }, x, y);
    return powScalar(io, T, b, x, y);
}

/// `sin x` into `s` and `cos x` into `c`, as `@sin` and `@cos`, the bits
/// of `sin` and `cos`; `s` or `c` may be `x`.
pub fn sincos(io: Io, comptime T: type, x: ConstStrided(T), s: Strided(T), c: Strided(T)) Error!void {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.elementwise.sincos: real only");
    return map.sinCos(io, T, x, s, c);
}

/// `sincos` by `acc`: `.low` is Arm's vector polynomial (`low/sincos.zig`),
/// `sin` within 1.92 ulp and `cos` 1.93 (`f32`), 3.18 and 3.19 (`f64`).
pub fn sincosWith(io: Io, comptime T: type, x: ConstStrided(T), s: Strided(T), c: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each2(io, T, low_sincos.SinCos(T){}, x, s, c);
    return sincos(io, T, x, s, c);
}

/// `arcsin x`, as `std.math.asin` (musl's); NaN past `[-1, 1]`.
pub fn asin(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .asin, x, y);
}

/// `asin` by `acc`: `.low` is Arm's vector polynomial (`low/asin.zig`),
/// within 2.41 ulp (`f32`) and 2.70 ulp (`f64`).
pub fn asinWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_asin.Asin(T){}, x, y);
    return asin(io, T, x, y);
}

/// `arccos x`, as `std.math.acos` (musl's); NaN past `[-1, 1]`.
pub fn acos(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .acos, x, y);
}

/// `acos` by `acc`: `.low` is Arm's vector polynomial (`low/acos.zig`),
/// within 1.32 ulp (`f32`) and 1.50 ulp (`f64`).
pub fn acosWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_acos.Acos(T){}, x, y);
    return acos(io, T, x, y);
}

/// `arctan x`, as `std.math.atan` (musl's).
pub fn atan(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .atan, x, y);
}

/// `atan` by `acc`: `.low` is Arm's vector polynomial (`low/atan.zig`),
/// within 2.12 ulp (`f32`) and 2.45 ulp (`f64`).
pub fn atanWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_atan.Atan(T){}, x, y);
    return atan(io, T, x, y);
}

/// The angle of `(x, y)` in `(-π, π]`, Fortran's `ATAN2(Y, X)` order, as
/// `std.math.atan2`.
pub fn atan2(io: Io, comptime T: type, y: ConstStrided(T), x: ConstStrided(T), z: Strided(T)) Error!void {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.elementwise.atan2: real only");
    return map.binary(io, T, .atan2, y, x, z);
}

/// `atan2` by `acc`: `.low` is Arm's vector polynomial (`low/atan2.zig`),
/// within 2.13 ulp (`f32`) and 1.97 ulp (`f64`).
pub fn atan2With(io: Io, comptime T: type, y: ConstStrided(T), x: ConstStrided(T), z: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.eachPair(io, T, low_atan2.Atan2(T){}, y, x, z);
    return atan2(io, T, y, x, z);
}

/// `sinh x`, as `std.math.sinh` (musl's).
pub fn sinh(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .sinh, x, y);
}

/// `sinh` by `acc`: `.low` is Arm's vector polynomial (`low/sinh.zig`),
/// within 2.26 ulp (`f32`) and 2.53 ulp (`f64`).
pub fn sinhWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_sinh.Sinh(T){}, x, y);
    return sinh(io, T, x, y);
}

/// `cosh x`, as `std.math.cosh` (musl's).
pub fn cosh(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .cosh, x, y);
}

/// `cosh` by `acc`: `.low` is Arm's vector polynomial (`low/cosh.zig`),
/// within 2.39 ulp (`f32`) and 2.63 ulp (`f64`).
pub fn coshWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_cosh.Cosh(T){}, x, y);
    return cosh(io, T, x, y);
}

/// `tanh x`, as `std.math.tanh` (musl's).
pub fn tanh(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .tanh, x, y);
}

/// `tanh` by `acc`: `.low` is Arm's vector polynomial (`low/tanh.zig`),
/// within 2.59 ulp (`f32`) and 2.71 ulp (`f64`).
pub fn tanhWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_tanh.Tanh(T){}, x, y);
    return tanh(io, T, x, y);
}

/// `arsinh x`, as `std.math.asinh` (musl's).
pub fn asinh(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .asinh, x, y);
}

/// `asinh` by `acc`: `.low` is Arm's vector polynomial (`low/asinh.zig`),
/// within 2.60 ulp (`f32`) and 2.87 ulp (`f64`).
pub fn asinhWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_asinh.Asinh(T){}, x, y);
    return asinh(io, T, x, y);
}

/// `arcosh x`; NaN below 1, as `std.math.acosh` (musl's).
pub fn acosh(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .acosh, x, y);
}

/// `acosh` by `acc`: `.low` is Arm's vector polynomial (`low/acosh.zig`),
/// within 3.22 ulp (`f32`) and 3.03 ulp (`f64`).
pub fn acoshWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_acosh.Acosh(T){}, x, y);
    return acosh(io, T, x, y);
}

/// `artanh x`; NaN past `[-1, 1]`, as `std.math.atanh` (musl's).
pub fn atanh(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .atanh, x, y);
}

/// `atanh` by `acc`: `.low` is Arm's vector polynomial (`low/atanh.zig`),
/// within 2.94 ulp (`f32`) and 3.31 ulp (`f64`).
pub fn atanhWith(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T), acc: Accuracy) Error!void {
    if (comptime low.available(T)) if (acc == .low) return map.each(io, T, T, low_atanh.Atanh(T){}, x, y);
    return atanh(io, T, x, y);
}

/// `ln |Γ(x)|`, as `std.math.lgamma` (musl's); `f32` and `f64`.
pub fn lgamma(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .lgamma, x, y);
}

/// `Γ(x)` (Fortran's `GAMMA`), as `std.math.gamma` (musl's `tgamma`); NaN
/// at the poles, the negative integers; `f32` and `f64`.
pub fn tgamma(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    return real(io, T, .tgamma, x, y);
}

/// Complex `x`'s angle in `(-π, π]`, as `std.math.complex.arg`
/// (`atan2(im, re)`).
pub fn angle(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(Float(T))) Error!void {
    if (comptime !isComplex(T)) @compileError("rstd.math.kernels.elementwise.angle: complex only");
    return map.unary(io, T, .angle, x, y);
}

/// Complex `x`'s conjugate, exact.
pub fn conjugate(io: Io, comptime T: type, x: ConstStrided(T), y: Strided(T)) Error!void {
    if (comptime !isComplex(T)) @compileError("rstd.math.kernels.elementwise.conjugate: complex only");
    return map.unary(io, T, .conjugate, x, y);
}

fn real(io: Io, comptime T: type, comptime op: map.Unary, x: ConstStrided(T), y: Strided(T)) Error!void {
    if (comptime isComplex(T)) @compileError("rstd.math.kernels.elementwise." ++ @tagName(op) ++ ": real only");
    return map.unary(io, T, op, x, y);
}

test {
    _ = @import("_test/elementwise.zig");
    _ = @import("low/_test/exp.zig");
    _ = @import("low/_test/exp2.zig");
    _ = @import("low/_test/expm1.zig");
    _ = @import("low/_test/log.zig");
    _ = @import("low/_test/log2.zig");
    _ = @import("low/_test/log10.zig");
    _ = @import("low/_test/log1p.zig");
    _ = @import("low/_test/sin.zig");
    _ = @import("low/_test/cos.zig");
    _ = @import("low/_test/sincos.zig");
    _ = @import("low/_test/sinh.zig");
    _ = @import("low/_test/cosh.zig");
    _ = @import("low/_test/tanh.zig");
    _ = @import("low/_test/asinh.zig");
    _ = @import("low/_test/acosh.zig");
    _ = @import("low/_test/atanh.zig");
    _ = @import("low/_test/asin.zig");
    _ = @import("low/_test/acos.zig");
    _ = @import("low/_test/atan.zig");
    _ = @import("low/_test/atan2.zig");
    _ = @import("low/_test/hypot.zig");
    _ = @import("low/_test/pow.zig");
    _ = @import("low/_test/tan.zig");
}
