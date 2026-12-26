//! The moments of a slice: mean, variance, standard deviation, mean
//! absolute deviation, skewness and kurtosis, through the kernel layer where
//! it has the sums (`kernels.blas.sumWith`, `kernels.stats.deviationSums`,
//! `absDeviationSum`, `centralMoments`).

const std = @import("std");
const blas = @import("../kernels/blas/__root__.zig");
const blas_types = @import("../kernels/blas/types.zig");
const kernels_stats = @import("../kernels/stats/__root__.zig");
const util = @import("util.zig");

const Io = std.Io;
const Complex = std.math.Complex;
const Wide = util.Wide;
const Elem = util.Elem;
const isComplex = util.isComplex;
const Real = util.Real;
const to = util.to;
const checkPair = util.checkPair;
const checkFloat = util.checkFloat;
const hasNan = util.hasNan;
const isNan = util.isNan;

/// The variance's divisor (`kernels.stats`').
pub const Normalize = kernels_stats.Normalize;

pub const MomentError = error{ EmptyInput, Canceled };

/// How the sums are taken (`blas.Summation`): as the BLAS's kernels do,
/// compensated (Neumaier's), or `.fast`, `f32` lanes for single precision;
/// the loops here, for integers and mixed types, sum it as `.plain`.
pub const Summation = blas.Summation;

/// Whether NaNs count (`kernels.stats.Nan`): `.include`, the plain
/// functions' (MATLAB's "includenan"), or `.omit` ("omitnan"), the moments
/// then over the other elements, NaN if there are none.
pub const Nan = kernels_stats.Nan;

/// The `*With` functions' options; each default is the plain function's.
pub const MomentOptions = struct {
    summation: Summation = .plain,
    nan: Nan = .include,
};

/// The mean of `xs` (a slice or array of integers, floats or `Complex`), as
/// `R`: a float for real elements, a `Complex` for complex ones. Floats of
/// `R`'s own type sum through the BLAS `sum`.
pub fn mean(io: Io, comptime R: type, xs: anytype) MomentError!R {
    return meanWith(io, R, xs, .{});
}

/// `mean`, summed and with NaNs as `options` says; complex elements of
/// `R`'s own type as two strided BLAS sums over their interleaved parts.
pub fn meanWith(io: Io, comptime R: type, xs: anytype, options: MomentOptions) MomentError!R {
    const E = Elem(@TypeOf(xs));
    comptime checkPair(R, E);
    if (xs.len == 0) return error.EmptyInput;
    const s = options.summation;
    if (comptime hasNan(E)) if (options.nan == .omit) return meanOmitNan(io, R, xs, s);
    const n: Real(R) = @floatFromInt(xs.len);
    if (comptime isComplex(E)) {
        if (comptime E == R and kernelFloat(Real(R))) {
            const F = Real(R);
            const sl: []const E = xs;
            const fl = @as([*]const F, @ptrCast(sl.ptr))[0 .. 2 * sl.len];
            const re = try blas.sumWith(io, F, .{ .data = fl, .n = sl.len, .stride = 2 }, s);
            const im = try blas.sumWith(io, F, .{ .data = fl[1..], .n = sl.len, .stride = 2 }, s);
            return .{ .re = re / n, .im = im / n };
        }
        const W = Wide(Real(R));
        var re: Acc(W) = .{};
        var im: Acc(W) = .{};
        for (xs) |x| {
            re.add(to(W, x.re), s);
            im.add(to(W, x.im), s);
        }
        return .{ .re = @as(Real(R), @floatCast(re.value())) / n, .im = @as(Real(R), @floatCast(im.value())) / n };
    }
    return try total(io, R, xs, s) / n;
}

/// `mean` over the elements that are not NaN: floats of `R`'s own type
/// through `kernels.stats.deviationSums` about 0, the rest in order here.
fn meanOmitNan(io: Io, comptime R: type, xs: anytype, s: Summation) MomentError!R {
    const E = Elem(@TypeOf(xs));
    const complex = comptime isComplex(E);
    if (comptime E == R and kernelFloat(Real(R))) {
        const sl: []const E = xs;
        const zero: E = if (complex) .{ .re = 0, .im = 0 } else 0;
        const d = try kernels_stats.deviationSums(io, E, s, .omit, zero, .of(sl));
        const n: Real(R) = @floatFromInt(d.count);
        return if (complex) .{ .re = d.sum.re / n, .im = d.sum.im / n } else d.sum / n;
    }
    const W = Wide(Real(R));
    var re: Acc(W) = .{};
    var im: Acc(W) = .{};
    var count: usize = 0;
    for (xs) |x| {
        if (isNan(E, x)) continue;
        count += 1;
        if (complex) {
            re.add(to(W, x.re), s);
            im.add(to(W, x.im), s);
        } else re.add(to(W, x), s);
    }
    const n: Real(R) = @floatFromInt(count);
    const mr = @as(Real(R), @floatCast(re.value())) / n;
    return if (complex) .{ .re = mr, .im = @as(Real(R), @floatCast(im.value())) / n } else mr;
}

/// The corrected two-pass variance (Chan, Golub and LeVeque): the mean `m`,
/// then `(Σd² − |Σd|²/n) / (n − 1)` for `d = x − m` (`|x − m|²` for complex
/// `xs`). `R` is a float.
pub fn variance(io: Io, comptime R: type, xs: anytype, normalize: Normalize) MomentError!R {
    return varianceWith(io, R, xs, normalize, .{});
}

/// `variance`, both passes summed and with NaNs as `options` says: floats of `R` (or
/// `Complex(R)`) through `kernels.stats.deviationSums`, other elements in
/// order here, in `f64` or wider.
pub fn varianceWith(io: Io, comptime R: type, xs: anytype, normalize: Normalize, options: MomentOptions) MomentError!R {
    const E = Elem(@TypeOf(xs));
    comptime checkFloat(R);
    const W = Wide(R);
    const M = if (comptime isComplex(E)) Complex(R) else R;
    const m = try meanWith(io, M, xs, options);
    const nan: Nan = if (comptime hasNan(E)) options.nan else .include;
    var sum_sq: W = undefined;
    var square_of_sum: W = undefined;
    var n: usize = 0;
    if (comptime E == M and kernelFloat(R)) {
        const sl: []const E = xs;
        const d = try kernels_stats.deviationSums(io, E, options.summation, nan, m, .of(sl));
        sum_sq = d.sum_sq;
        square_of_sum = if (comptime isComplex(E)) @as(W, d.sum.re) * d.sum.re + @as(W, d.sum.im) * d.sum.im else @as(W, d.sum) * d.sum;
        n = d.count;
    } else {
        const s = options.summation;
        var sq: Acc(W) = .{};
        var re: Acc(W) = .{};
        var im: Acc(W) = .{};
        for (xs) |x| {
            if (nan == .omit and isNan(E, x)) continue;
            n += 1;
            if (comptime isComplex(E)) {
                const dr = to(W, x.re) - @as(W, m.re);
                const di = to(W, x.im) - @as(W, m.im);
                re.add(dr, s);
                im.add(di, s);
                sq.add(dr * dr + di * di, s);
            } else {
                const d = to(W, x) - @as(W, m);
                re.add(d, s);
                sq.add(d * d, s);
            }
        }
        sum_sq = sq.value();
        square_of_sum = re.value() * re.value() + im.value() * im.value();
    }
    // a sample of one: 0, or NaN from a NaN or an infinity; of none, NaN
    const div = if (normalize == .sample and n > 1) n - 1 else n;
    return @floatCast((sum_sq - square_of_sum / @as(W, @floatFromInt(n))) / @as(W, @floatFromInt(div)));
}

pub fn stdDev(io: Io, comptime R: type, xs: anytype, normalize: Normalize) MomentError!R {
    return @sqrt(try variance(io, R, xs, normalize));
}

/// `stdDev`, summed as `options` says.
pub fn stdDevWith(io: Io, comptime R: type, xs: anytype, normalize: Normalize, options: MomentOptions) MomentError!R {
    return @sqrt(try varianceWith(io, R, xs, normalize, options));
}

/// The mean absolute deviation of `xs`, `mean(|x − mean(x)|)` (MATLAB's
/// `mad(x)`), `|·|` a complex element's magnitude. `R` is a float.
pub fn meanAbsDeviation(io: Io, comptime R: type, xs: anytype) MomentError!R {
    return meanAbsDeviationWith(io, R, xs, .{});
}

/// `meanAbsDeviation`, both passes summed and with NaNs as `options` says:
/// floats of `R` (or `Complex(R)`) through `kernels.stats.absDeviationSum`,
/// other elements in order here, in `f64` or wider.
pub fn meanAbsDeviationWith(io: Io, comptime R: type, xs: anytype, options: MomentOptions) MomentError!R {
    const E = Elem(@TypeOf(xs));
    comptime checkFloat(R);
    const W = Wide(R);
    const M = if (comptime isComplex(E)) Complex(R) else R;
    const m = try meanWith(io, M, xs, options);
    const nan: Nan = if (comptime hasNan(E)) options.nan else .include;
    var sum: W = undefined;
    var n: usize = 0;
    if (comptime E == M and kernelFloat(R)) {
        const sl: []const E = xs;
        const d = try kernels_stats.absDeviationSum(io, E, options.summation, nan, m, .of(sl));
        sum = d.sum;
        n = d.count;
    } else {
        var acc: Acc(W) = .{};
        for (xs) |x| {
            if (nan == .omit and isNan(E, x)) continue;
            n += 1;
            const a = if (comptime isComplex(E))
                std.math.hypot(to(W, x.re) - @as(W, m.re), to(W, x.im) - @as(W, m.im))
            else
                @abs(to(W, x) - @as(W, m));
            acc.add(a, options.summation);
        }
        sum = acc.value();
    }
    // of none, NaN
    return @floatCast(sum / @as(W, @floatFromInt(n)));
}

/// The skewness of real `xs`, `m3 / m2^1.5` over the central moments
/// `m_p = Σ(x − x̄)^p / n`: SciPy's `skew` with `bias=True` (its default and
/// MATLAB's) for `.population`; for `.sample`, where `n > 2`, adjusted by
/// `√(n (n − 1)) / (n − 2)` (`bias=False`, MATLAB's flag 0). NaN where the
/// elements are all equal, as SciPy tells: `m2 <= (eps · x̄)²`
/// (`scipy/stats/_stats_py.py`, v1.18.1). `R` is a float.
pub fn skewness(io: Io, comptime R: type, xs: anytype, normalize: Normalize) MomentError!R {
    return skewnessWith(io, R, xs, normalize, .{});
}

/// `skewness`, summed and with NaNs as `options` says.
pub fn skewnessWith(io: Io, comptime R: type, xs: anytype, normalize: Normalize, options: MomentOptions) MomentError!R {
    const c = try central(io, R, xs, options);
    if (c.flat) return std.math.nan(R);
    const g = c.m3 / (c.m2 * @sqrt(c.m2));
    if (normalize == .population or c.n <= 2) return @floatCast(g);
    const n: Wide(R) = @floatFromInt(c.n);
    return @floatCast(@sqrt((n - 1) * n) / (n - 2) * g);
}

/// The excess kurtosis of real `xs`, `m4 / m2² − 3` over the central
/// moments (SciPy's `kurtosis` with `fisher=True` and `bias=True`, its
/// defaults; MATLAB's `kurtosis` is 3 more) for `.population`; for
/// `.sample`, where `n > 3`, SciPy's `bias=False` estimate
/// `((n² − 1) m4 / m2² − 3 (n − 1)²) / ((n − 2) (n − 3))`. NaN where the
/// elements are all equal, as `skewness`. `R` is a float.
pub fn kurtosis(io: Io, comptime R: type, xs: anytype, normalize: Normalize) MomentError!R {
    return kurtosisWith(io, R, xs, normalize, .{});
}

/// `kurtosis`, summed and with NaNs as `options` says.
pub fn kurtosisWith(io: Io, comptime R: type, xs: anytype, normalize: Normalize, options: MomentOptions) MomentError!R {
    const c = try central(io, R, xs, options);
    if (c.flat) return std.math.nan(R);
    const b = c.m4 / (c.m2 * c.m2);
    if (normalize == .population or c.n <= 3) return @floatCast(b - 3);
    const n: Wide(R) = @floatFromInt(c.n);
    return @floatCast(((n * n - 1) * b - 3 * (n - 1) * (n - 1)) / ((n - 2) * (n - 3)));
}

/// The central moments `m2`, `m3`, `m4` in `W`, over `n` elements, and
/// whether the elements are all equal.
fn Central(comptime W: type) type {
    return struct { m2: W, m3: W, m4: W, n: usize, flat: bool };
}

/// The mean `x̄`, then the sums of `d = x − x̄` to the fourth power (floats
/// of `R` through `kernels.stats.centralMoments`, other elements in order
/// here), then the binomial expansion of `(d − δ)^p`, `δ = Σd / n`, which
/// removes the mean's rounding: the higher-order form of Chan, Golub and
/// LeVeque's correction (Pébay, "Formulas for robust, one-pass parallel
/// computation of covariances and arbitrary-order statistical moments",
/// Sandia report SAND2008-6212, 2008).
fn central(io: Io, comptime R: type, xs: anytype, options: MomentOptions) MomentError!Central(Wide(R)) {
    const E = Elem(@TypeOf(xs));
    comptime checkFloat(R);
    const W = Wide(R);
    const m = try meanWith(io, R, xs, options);
    const nan: Nan = if (comptime hasNan(E)) options.nan else .include;
    var s: [4]W = undefined;
    var count: usize = 0;
    if (comptime E == R and kernelFloat(R)) {
        const sl: []const E = xs;
        const c = try kernels_stats.centralMoments(io, E, options.summation, nan, m, .of(sl));
        s = .{ c.sum, c.m2, c.m3, c.m4 };
        count = c.count;
    } else {
        var acc: [4]Acc(W) = @splat(.{});
        for (xs) |x| {
            if (nan == .omit and isNan(E, x)) continue;
            count += 1;
            const d = to(W, x) - @as(W, m);
            const d2 = d * d;
            acc[0].add(d, options.summation);
            acc[1].add(d2, options.summation);
            acc[2].add(d2 * d, options.summation);
            acc[3].add(d2 * d2, options.summation);
        }
        for (&s, acc) |*v, a| v.* = a.value();
    }
    const n: W = @floatFromInt(count);
    const t = s[0] / n;
    const m2 = (s[1] - t * s[0]) / n;
    const m3 = (s[2] - 3 * t * s[1] + 2 * t * t * s[0]) / n;
    const m4 = (s[3] - 4 * t * s[2] + 6 * t * t * s[1] - 3 * t * t * t * s[0]) / n;
    const tiny = @as(W, std.math.floatEps(R)) * @as(W, m);
    return .{ .m2 = m2, .m3 = m3, .m4 = m4, .n = count, .flat = m2 <= tiny * tiny };
}

/// The float types the kernel layer's sums take.
fn kernelFloat(comptime F: type) bool {
    return F == f32 or F == f64 or F == blas_types.XDouble;
}

/// The sum of real `xs` as `R`: the BLAS's where the elements are `R` and
/// it has a `sum` for them, else in order here.
fn total(io: Io, comptime R: type, xs: anytype, s: Summation) error{Canceled}!R {
    const E = Elem(@TypeOf(xs));
    if (comptime E == R and kernelFloat(R)) {
        const sl: []const R = xs;
        return blas.sumWith(io, R, .of(sl), s);
    }
    const W = Wide(R);
    var acc: Acc(W) = .{};
    for (xs) |x| acc.add(to(W, x), s);
    return @floatCast(acc.value());
}

/// A running sum, plain or with Neumaier's compensation.
fn Acc(comptime W: type) type {
    return struct {
        sum: W = 0,
        c: W = 0,

        fn add(a: *@This(), x: W, s: Summation) void {
            const t = a.sum + x;
            if (s == .compensated) {
                if (@abs(a.sum) >= @abs(x)) a.c += (a.sum - t) + x else a.c += (x - t) + a.sum;
            }
            a.sum = t;
        }

        fn value(a: @This()) W {
            return a.sum + a.c;
        }
    };
}
