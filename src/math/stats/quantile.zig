//! The median, the median absolute deviation and quantiles (Hyndman and
//! Fan's nine) of a slice, by selecting the order statistics each reads
//! from a copy: O(n log k) for k of them (#1163); below a size measured per
//! target, by sorting the copy, which is faster there (#1252).

const std = @import("std");
const sysinfo = @import("builtin");
const sort = @import("../../sort.zig");
const scalar = @import("../scalar.zig");
const util = @import("util.zig");
const kernels_stats = @import("../kernels/stats/__root__.zig");
const mad = @import("../kernels/stats/mad.zig");
const select = @import("../kernels/stats/select.zig");

const Allocator = std.mem.Allocator;
const Wide = util.Wide;
const Elem = util.Elem;
const isComplex = util.isComplex;
const Real = util.Real;
const to = util.to;
const checkPair = util.checkPair;
const checkReal = util.checkReal;
const checkFloat = util.checkFloat;
const isNan = util.isNan;
const midpoint = mad.midpoint;

pub const MedianError = error{ EmptyInput, OutOfMemory };

/// Whether NaNs count (`kernels.stats.Nan`, as the moments' options).
const Nan = kernels_stats.Nan;

/// `medianWith`'s options; each default is `median`'s.
pub const MedianOptions = struct { nan: Nan = .include };

const apple_arm = sysinfo.target.cpu.arch == .aarch64 and sysinfo.target.os.tag.isDarwin();

/// The count, NaNs omitted, below which the real median sorts its copy
/// instead of selecting: on Apple's arm64 (the M6, one thread) the sort ran
/// 1.11 to 1.41 times as fast below 5; the selection won from 5 there and
/// from 3 on the Intel Mac (issue #1252).
pub const median_sort_below: usize = if (apple_arm) 5 else 0;

/// The counts, NaNs omitted, below which quantiles of 1, 2 to 4, 5 to 8, 9
/// to 16 and 17 or more probabilities sort their copy instead of selecting
/// them, one sort against selections that grow with the count: crossovers
/// on the M6 and, for every x86_64, the Intel Mac, one thread (issue #1252);
/// elsewhere the selections.
const quantile_sort_below: [5]usize = if (apple_arm)
    .{ 24, 20, 1024, 1024, 1024 }
else if (sysinfo.target.cpu.arch == .x86_64)
    .{ 10, 20, 128, 192, 384 }
else
    @splat(0);

/// The count below which quantiles of `count` probabilities sort.
pub fn quantileSortBelow(count: usize) usize {
    const tier: usize = if (count <= 1) 0 else if (count <= 4) 1 else if (count <= 8) 2 else if (count <= 16) 3 else 4;
    return quantile_sort_below[tier];
}

/// The median of `xs` as `R` (a `Complex` for complex `xs`, in MATLAB's
/// order, `rstd.sort`'s); of an even count, the middle two's midpoint,
/// their mean where one is infinite, as NumPy's and MATLAB's. Selects the
/// middle of a copy in O(n), the elements a stable sort would put there
/// (#1163), or sorts it below `median_sort_below`; `xs` is untouched. NaN
/// if `xs` holds one, as MATLAB's.
pub fn median(allocator: Allocator, comptime R: type, xs: anytype) MedianError!R {
    return medianWith(allocator, R, xs, .{});
}

/// `median`, with NaNs as `options` says: omitted, the median of the rest,
/// NaN if there is none.
pub fn medianWith(allocator: Allocator, comptime R: type, xs: anytype, options: MedianOptions) MedianError!R {
    return medianFrom(allocator, R, xs, options, median_sort_below);
}

/// `medianWith`, selecting from `from` elements (NaNs omitted) on and
/// sorting below, so tests reach both paths.
pub fn medianFrom(allocator: Allocator, comptime R: type, xs: anytype, options: MedianOptions, from: usize) MedianError!R {
    const E = Elem(@TypeOf(xs));
    comptime checkPair(R, E);
    if (xs.len == 0) return error.EmptyInput;
    const copy = try allocator.alloc(E, xs.len);
    defer allocator.free(copy);
    const g = gather(E, copy, xs, options.nan);
    // the last NaN, which a stable sort puts last, is the median
    if (g.nan) |x| return as(R, E, x);
    const s = g.values;
    const n = s.len;
    if (n == 0) return nanOf(R);
    const mid = [2]usize{ (n - 1) / 2, n / 2 };
    order(E, s, xs, if (n % 2 == 1) mid[1..] else &mid, from);
    if (n % 2 == 1) return as(R, E, s[n / 2]);
    const lo = s[n / 2 - 1];
    const hi = s[n / 2];
    if (comptime isComplex(E)) {
        const F = Real(R);
        return .{ .re = midpoint(F, to(F, lo.re), to(F, hi.re)), .im = midpoint(F, to(F, lo.im), to(F, hi.im)) };
    }
    return midpoint(R, to(R, lo), to(R, hi));
}

/// The median absolute deviation of real `xs`, `median(|x − median(x)|)`,
/// as `R` (`kernels.stats.medianAbsDeviation`: SciPy's
/// `median_abs_deviation`, MATLAB's `mad(x, 1)`). Times `1 / Φ⁻¹(3/4)`,
/// about 1.4826 (SciPy's `scale="normal"`), it estimates a normal sample's
/// standard deviation. Selects on a copy; NaN if `xs` holds one.
pub fn medianAbsDeviation(allocator: Allocator, comptime R: type, xs: anytype) MedianError!R {
    return medianAbsDeviationWith(allocator, R, xs, .{});
}

/// `medianAbsDeviation`, with NaNs as `options` says: omitted, that of the
/// rest, NaN if there is none. Elements other than `R` are copied as `R`
/// first.
pub fn medianAbsDeviationWith(allocator: Allocator, comptime R: type, xs: anytype, options: MedianOptions) MedianError!R {
    const E = Elem(@TypeOf(xs));
    comptime checkOrdered(E);
    comptime checkFloat(R);
    if (comptime E == R) return kernels_stats.medianAbsDeviation(allocator, R, options.nan, xs);
    if (xs.len == 0) return error.EmptyInput;
    const c = try allocator.alloc(R, xs.len);
    defer allocator.free(c);
    for (c, xs) |*d, x| d.* = to(R, x);
    return kernels_stats.medianAbsDeviation(allocator, R, options.nan, c);
}

/// Hyndman and Fan's nine (The American Statistician 50(4), 1996), in their
/// order, under NumPy's names. `linear` is type 7 (NumPy, R), `hazen` type 5
/// (MATLAB), `weibull` type 6 (SPSS).
pub const QuantileMethod = enum {
    inverted_cdf,
    averaged_inverted_cdf,
    closest_observation,
    interpolated_inverted_cdf,
    hazen,
    weibull,
    linear,
    median_unbiased,
    normal_unbiased,
};

/// The `*With` quantiles' options; each default is the plain function's.
/// Omitting NaNs takes the quantiles of the rest, NaN if there is none.
pub const QuantileOptions = struct {
    method: QuantileMethod = .linear,
    nan: Nan = .include,
};

pub const QuantileError = error{ EmptyInput, OutOfMemory, ProbabilityOutOfRange };
pub const QuantileIntoError = QuantileError || error{SliceTooShort};

/// One quantile of `xs` per `p`, each in [0, 1], NumPy's `linear`; owned
/// by the caller. Selects the order statistics they read from a copy, or
/// sorts it below `quantileSortBelow(p.len)` elements; the same bits.
pub fn quantile(allocator: Allocator, comptime R: type, xs: anytype, p: []const R) QuantileError![]R {
    return quantileWith(allocator, R, xs, p, .{});
}

/// `quantile` by `options.method`.
pub fn quantileWith(allocator: Allocator, comptime R: type, xs: anytype, p: []const R, options: QuantileOptions) QuantileError![]R {
    const out = try allocator.alloc(R, p.len);
    errdefer allocator.free(out);
    try quantiles(allocator, R, out, xs, p, options);
    return out;
}

/// `quantile` into `out[0..p.len]`; the allocator holds a copy
/// of `xs` and the picked indices.
pub fn quantileInto(allocator: Allocator, comptime R: type, out: []R, xs: anytype, p: []const R) QuantileIntoError!void {
    return quantileIntoWith(allocator, R, out, xs, p, .{});
}

/// `quantileInto` by `options.method`.
pub fn quantileIntoWith(allocator: Allocator, comptime R: type, out: []R, xs: anytype, p: []const R, options: QuantileOptions) QuantileIntoError!void {
    return quantileIntoFrom(allocator, R, out, xs, p, options, quantileSortBelow(p.len));
}

/// `quantileIntoWith`, selecting from `from` elements (NaNs omitted) on and
/// sorting below, so tests reach both paths.
pub fn quantileIntoFrom(allocator: Allocator, comptime R: type, out: []R, xs: anytype, p: []const R, options: QuantileOptions, from: usize) QuantileIntoError!void {
    if (out.len < p.len) return error.SliceTooShort;
    return quantilesFrom(allocator, R, out, xs, p, options, from);
}

fn quantiles(allocator: Allocator, comptime R: type, out: []R, xs: anytype, p: []const R, options: QuantileOptions) QuantileError!void {
    return quantilesFrom(allocator, R, out, xs, p, options, quantileSortBelow(p.len));
}

fn quantilesFrom(allocator: Allocator, comptime R: type, out: []R, xs: anytype, p: []const R, options: QuantileOptions, from: usize) QuantileError!void {
    const E = Elem(@TypeOf(xs));
    comptime checkOrdered(E);
    comptime checkFloat(R);
    if (xs.len == 0) return error.EmptyInput;
    for (p) |q| if (!(q >= 0 and q <= 1)) return error.ProbabilityOutOfRange;
    const copy = try allocator.alloc(E, xs.len);
    defer allocator.free(copy);
    const g = gather(E, copy, xs, options.nan);
    // a NaN makes every quantile NaN, as NumPy's: the last, as a stable sort
    if (g.nan) |x| {
        @memset(out[0..p.len], to(R, x));
        return;
    }
    const s = g.values;
    if (s.len == 0) {
        @memset(out[0..p.len], nanOf(R));
        return;
    }
    if (s.len < from) {
        sort.sort(E, s, .ascend);
        for (out[0..p.len], p) |*o, q| o.* = quantileOf(R, E, s, pick(R, s.len, q, options.method));
        return;
    }
    // the order statistics the quantiles read, selected in one pass
    const ks = try allocator.alloc(usize, 2 * p.len);
    defer allocator.free(ks);
    for (p, 0..) |q, i| {
        const at = pick(R, s.len, q, options.method);
        ks[2 * i] = at.lo;
        ks[2 * i + 1] = at.hi;
    }
    std.mem.sort(usize, ks, {}, std.sort.asc(usize));
    var u: usize = 0;
    for (ks) |k| {
        if (u > 0 and ks[u - 1] == k) continue;
        ks[u] = k;
        u += 1;
    }
    order(E, s, xs, ks[0..u], 0);
    for (out[0..p.len], p) |*o, q| o.* = quantileOf(R, E, s, pick(R, s.len, q, options.method));
}

/// `s`, gathered from `xs`, with the elements at `ks` (ascending) those a
/// stable sort puts there: sorted below `from` elements (complex never),
/// else selected, then any zero among them the one the sort puts there.
fn order(comptime E: type, s: []E, xs: anytype, ks: []const usize, from: usize) void {
    if (!isComplex(E) and s.len < from) return sort.sort(E, s, .ascend);
    select.selectEach(E, s, ks);
    if (comptime @typeInfo(E) == .float) stableZeros(E, s, xs, ks);
}

/// The zeros at `ks` of the selected `s` set to those a stable sort puts
/// there: `-0` and `+0` tie, so the sort keeps `xs`' order (NaNs skipped),
/// and selection moves them (#1252).
fn stableZeros(comptime E: type, s: []E, xs: anytype, ks: []const usize) void {
    var below: ?usize = null;
    for (ks) |k| {
        if (s[k] != 0) continue;
        const b = below orelse count: {
            var c: usize = 0;
            for (xs) |x| c += @intFromBool(@as(E, x) < 0);
            below = c;
            break :count c;
        };
        var j = k - b;
        for (xs) |x| {
            const e: E = x;
            if (e != 0) continue;
            if (j == 0) {
                s[k] = e;
                break;
            }
            j -= 1;
        }
    }
}

/// Where a quantile reads the sorted sample: `s[lo]`, or with `t` the `lerp`
/// of `s[lo]` and `s[hi]`.
fn Pick(comptime W: type) type {
    return struct { lo: usize, hi: usize, t: ?W };
}

/// NumPy's `_quantile` on `len` sorted elements (numpy/lib/
/// _function_base_impl.py, v2.1): the method's virtual index, then the two
/// neighbors and `gamma`. `scalar.floor`, as `@floor` keeps fractions on
/// x87 (issue #481).
fn pick(comptime R: type, len: usize, p: R, method: QuantileMethod) Pick(Wide(R)) {
    const W = Wide(R);
    const n: W = @floatFromInt(len);
    const q: W = p;
    const last = len - 1;
    switch (method) {
        .inverted_cdf, .closest_observation => {
            // the discontinuous ones pick an order statistic
            const vi = if (method == .inverted_cdf) n * q - 1 else n * q - 1 - 0.5;
            const prev = scalar.floor(vi);
            const exact = vi == prev;
            const take_prev = if (method == .inverted_cdf) exact else exact and @mod(prev, 2) == 0;
            const k = index(W, if (take_prev) prev else prev + 1, last);
            return .{ .lo = k, .hi = k, .t = null };
        },
        .averaged_inverted_cdf => {
            const vi = n * q - 1;
            const prev = scalar.floor(vi);
            const gamma: W = if (vi == prev) 0.5 else 1;
            return .{ .lo = index(W, prev, last), .hi = index(W, prev + 1, last), .t = gamma };
        },
        else => {
            const ab: [2]W = switch (method) {
                .interpolated_inverted_cdf => .{ 0, 1 },
                .hazen => .{ 0.5, 0.5 },
                .weibull => .{ 0, 0 },
                .linear => .{ 1, 1 },
                .median_unbiased => .{ 1.0 / 3.0, 1.0 / 3.0 },
                .normal_unbiased => .{ 3.0 / 8.0, 3.0 / 8.0 },
                .inverted_cdf, .averaged_inverted_cdf, .closest_observation => unreachable,
            };
            const vi = n * q + (ab[0] + q * (1 - ab[0] - ab[1])) - 1;
            // `_get_indexes`: past either end, that end
            if (vi < 0) return .{ .lo = 0, .hi = 0, .t = null };
            if (vi >= @as(W, @floatFromInt(last))) return .{ .lo = last, .hi = last, .t = null };
            const prev = scalar.floor(vi);
            return .{ .lo = index(W, prev, last), .hi = index(W, prev + 1, last), .t = vi - prev };
        },
    }
}

/// The quantile `at` picks from `s`, whose picked elements are in place.
fn quantileOf(comptime R: type, comptime E: type, s: []const E, at: Pick(Wide(R))) R {
    const a = to(R, s[at.lo]);
    return if (at.t) |t| lerp(R, a, to(R, s[at.hi]), t) else a;
}

/// A virtual index clamped to `0..last`.
fn index(comptime W: type, k: W, last: usize) usize {
    if (!(k > 0)) return 0;
    const u: usize = @intFromFloat(@min(k, @as(W, @floatFromInt(last))));
    return @min(u, last);
}

/// NumPy's `_lerp`: from `a` for `t < 0.5`, from `b` past it, so the ends
/// are exact.
fn lerp(comptime F: type, a: F, b: F, t: anytype) F {
    const W = @TypeOf(t);
    const aw: W = a;
    const bw: W = b;
    const d = bw - aw;
    return @floatCast(if (t >= 0.5) bw - d * (1 - t) else aw + d * t);
}

fn Gathered(comptime E: type) type {
    return struct { values: []E, nan: ?E };
}

/// `xs` copied into `buf` (`xs.len` long), without its NaNs where `nan`
/// omits them; where it includes them, the last NaN in `xs` if any.
fn gather(comptime E: type, buf: []E, xs: anytype, nan: Nan) Gathered(E) {
    var n: usize = 0;
    var last_nan: ?E = null;
    for (xs) |x| {
        const e: E = x;
        if (isNan(E, e)) {
            if (nan == .include) last_nan = e;
            continue;
        }
        buf[n] = e;
        n += 1;
    }
    return .{ .values = buf[0..n], .nan = last_nan };
}

/// `x` as `R`, part by part for complex.
fn as(comptime R: type, comptime E: type, x: E) R {
    if (comptime isComplex(E)) {
        const F = Real(R);
        return .{ .re = to(F, x.re), .im = to(F, x.im) };
    }
    return to(R, x);
}

fn nanOf(comptime R: type) R {
    const F = Real(R);
    return if (comptime isComplex(R)) .{ .re = std.math.nan(F), .im = std.math.nan(F) } else std.math.nan(F);
}

/// The quantiles' elements: integers and floats, as MATLAB's `quantile`.
fn checkOrdered(comptime E: type) void {
    if (isComplex(E)) @compileError("rstd.stats: quantiles of complex " ++ @typeName(E) ++ " are not defined");
    checkReal(E);
}
