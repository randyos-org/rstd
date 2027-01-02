//! `rstd.math.fft`'s trigonometric transforms (#1143): SciPy's `dct`,
//! `idct`, `dst` and `idst`, and the MDCT, each planned per call over
//! `kernels.fft`'s `TrigTransformPlan` and `ModifiedCosineTransform`, the
//! result allocated.

const std = @import("std");
const rstd = @import("rstd");
const kernels_fft = rstd.math.kernels.fft;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Kind = kernels_fft.TrigTransformKind;
const Normalization = kernels_fft.Normalization;

/// SciPy's `type`: I to IV.
pub const TrigType = enum { i, ii, iii, iv };

/// The `*With` transforms' options; each default is the plain function's,
/// SciPy's.
pub const TrigOptions = struct {
    type: TrigType = .ii,
    /// As SciPy's `norm`: `.backward` leaves the forward unscaled and
    /// scales the inverse, so a round trip gives back its input.
    normalization: Normalization = .backward,
};

/// `ZeroLength` for no input, `LengthTooShort` for a type I DCT of one
/// point, which SciPy refuses too.
pub const TrigError = error{ OutOfMemory, ZeroLength, LengthTooShort, Canceled };

/// `OddLength`: the MDCT's `n` must be even (`mdct`'s input a multiple of
/// 4 long, `imdct`'s of 2).
pub const MdctError = error{ OutOfMemory, ZeroLength, OddLength };

/// The type II DCT of `x`, unscaled: `y(k) = 2 Σ x(j) cos(π k (2j + 1) / 2n)`.
pub fn dct(allocator: Allocator, io: Io, comptime T: type, x: []const T) TrigError![]T {
    return dctWith(allocator, io, T, x, .{});
}

/// `dct`'s inverse: the type III DCT divided by `2 n`.
pub fn idct(allocator: Allocator, io: Io, comptime T: type, x: []const T) TrigError![]T {
    return idctWith(allocator, io, T, x, .{});
}

/// The type II DST of `x`, unscaled: `y(k) = 2 Σ x(j) sin(π (k + 1) (2j + 1) / 2n)`.
pub fn dst(allocator: Allocator, io: Io, comptime T: type, x: []const T) TrigError![]T {
    return dstWith(allocator, io, T, x, .{});
}

/// `dst`'s inverse: the type III DST divided by `2 n`.
pub fn idst(allocator: Allocator, io: Io, comptime T: type, x: []const T) TrigError![]T {
    return idstWith(allocator, io, T, x, .{});
}

/// The DCT of `options.type`, scaled as `options.normalization` asks.
pub fn dctWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, options: TrigOptions) TrigError![]T {
    return run(allocator, io, T, x, kind(true, options.type), options.normalization);
}

/// The inverse of `dctWith` at the same options: SciPy's `idct`.
pub fn idctWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, options: TrigOptions) TrigError![]T {
    return run(allocator, io, T, x, kind(true, inverse(options.type)), other(options.normalization));
}

/// The DST of `options.type`, scaled as `options.normalization` asks.
pub fn dstWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, options: TrigOptions) TrigError![]T {
    return run(allocator, io, T, x, kind(false, options.type), options.normalization);
}

/// The inverse of `dstWith` at the same options: SciPy's `idst`.
pub fn idstWith(allocator: Allocator, io: Io, comptime T: type, x: []const T, options: TrigOptions) TrigError![]T {
    return run(allocator, io, T, x, kind(false, inverse(options.type)), other(options.normalization));
}

/// The MDCT of the `2 n` samples in `x`: `n` coefficients,
/// `X(k) = Σ x(j) cos(π/n (j + 1/2 + n/2)(k + 1/2))`.
pub fn mdct(allocator: Allocator, comptime T: type, x: []const T) MdctError![]T {
    if (x.len % 2 == 1) return error.OddLength;
    var plan = try mdctPlan(allocator, T, x.len / 2);
    defer plan.deinit(allocator);
    const out = try allocator.alloc(T, x.len / 2);
    errdefer allocator.free(out);
    const scratch = try allocator.alloc(T, plan.scratchLen());
    defer allocator.free(scratch);
    // buffers sized here
    plan.forward(out, x, scratch) catch unreachable;
    return out;
}

/// The `2 n` samples back from `n` MDCT coefficients, scaled by `2 / n` and
/// still aliased: windowed overlap-add at hop `n` with a Princen-Bradley
/// window (sine, KBD) gives back the input.
pub fn imdct(allocator: Allocator, comptime T: type, x: []const T) MdctError![]T {
    var plan = try mdctPlan(allocator, T, x.len);
    defer plan.deinit(allocator);
    const out = try allocator.alloc(T, 2 * x.len);
    errdefer allocator.free(out);
    const scratch = try allocator.alloc(T, plan.scratchLen());
    defer allocator.free(scratch);
    // buffers sized here
    plan.backward(out, x, scratch) catch unreachable;
    return out;
}

fn mdctPlan(allocator: Allocator, comptime T: type, n: usize) MdctError!kernels_fft.ModifiedCosineTransform(T) {
    return kernels_fft.ModifiedCosineTransform(T).init(allocator, n) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.ZeroLength => error.ZeroLength,
        error.OddLength => error.OddLength,
        // no stub path
        error.NotImplemented => unreachable,
    };
}

/// One transform of a copy of `x`.
fn run(allocator: Allocator, io: Io, comptime T: type, x: []const T, k: Kind, normalization: Normalization) TrigError![]T {
    var plan = kernels_fft.TrigTransformPlan(T).init(allocator, x.len, k) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.ZeroLength => error.ZeroLength,
        error.LengthTooShort => error.LengthTooShort,
        // `TrigTransformPlan` has no stub path
        error.NotImplemented => unreachable,
    };
    defer plan.deinit(allocator);
    const out = try allocator.dupe(T, x);
    errdefer allocator.free(out);
    const scratch = try allocator.alloc(T, plan.scratchLen());
    defer allocator.free(scratch);
    plan.transform(io, out, scratch, .{}, normalization) catch |e| return switch (e) {
        error.Canceled => error.Canceled,
        // buffers sized here, one transform
        error.SliceTooShort, error.NotImplemented => unreachable,
    };
    return out;
}

fn kind(cosine: bool, t: TrigType) Kind {
    return switch (t) {
        .i => if (cosine) .dct1 else .dst1,
        .ii => if (cosine) .dct2 else .dst2,
        .iii => if (cosine) .dct3 else .dst3,
        .iv => if (cosine) .dct4 else .dst4,
    };
}

/// A type's inverse kind: II and III swap, I and IV are their own.
fn inverse(t: TrigType) TrigType {
    return switch (t) {
        .i, .iv => t,
        .ii => .iii,
        .iii => .ii,
    };
}

/// The inverse's scale: on the other side, `ortho` on both.
fn other(n: Normalization) Normalization {
    return switch (n) {
        .backward => .forward,
        .forward => .backward,
        .ortho => .ortho,
    };
}
