//! `medianAbsDeviation`: `median(|x − median(x)|)`, SciPy's
//! `stats.median_abs_deviation` with its default `scale=1.0` (MATLAB's
//! `mad(x, 1)`), over one sorted copy (#1148).

const std = @import("std");
const sort = @import("../../../sort.zig");
const deviation = @import("deviation.zig");

const Allocator = std.mem.Allocator;
const Nan = deviation.Nan;

pub const MadError = error{ EmptyInput, OutOfMemory };

/// `median(|x − median(x)|)` of real `x`, a median of an even count the
/// `midpoint` of the middle two, as `rstd.math.stats.median`; NaN if `x`
/// holds one, unless `nan` omits them (NaN then if all are), and NaN where
/// the median is infinite, as its deviations hold `inf − inf`. Sorts a
/// copy, so `x` is untouched; the deviations are then two sorted runs, and
/// their median a merge walk to the middle.
pub fn medianAbsDeviation(allocator: Allocator, comptime T: type, nan: Nan, x: []const T) MadError!T {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.stats.medianAbsDeviation: " ++ @typeName(T) ++ " is not a float type");
    if (x.len == 0) return error.EmptyInput;
    const s = try allocator.dupe(T, x);
    defer allocator.free(s);
    sort.sort(T, s, .ascend);
    // NaNs sort last
    var n = s.len;
    if (nan == .include and std.math.isNan(s[n - 1])) return std.math.nan(T);
    while (n > 0 and std.math.isNan(s[n - 1])) n -= 1;
    if (n == 0) return std.math.nan(T);
    const m = middle(T, s[0..n]);
    if (!std.math.isFinite(m)) return std.math.nan(T);
    return deviationMiddle(T, s[0..n], m);
}

/// The median of the sorted `s`.
fn middle(comptime T: type, s: []const T) T {
    const n = s.len;
    return if (n % 2 == 1) s[n / 2] else midpoint(T, s[n / 2 - 1], s[n / 2]);
}

/// `a` and `b`'s midpoint, taken in `f64` or wider, as NumPy's `_lerp` at
/// 1/2; it lies between them, as rounding is monotonic. With an infinity,
/// their mean, as NumPy's and MATLAB's `median` (#1149). `rstd.math.stats`'
/// medians take it too.
pub fn midpoint(comptime T: type, a: T, b: T) T {
    const W = if (@bitSizeOf(T) < 64) f64 else T;
    const aw: W = a;
    const bw: W = b;
    const d = bw - aw;
    return @floatCast(if (std.math.isFinite(d)) bw - d * 0.5 else aw + bw);
}

/// The median of `|s − m|` for the sorted `s` and its median `m`: the
/// deviations of `s[0..n/2]`, all at most `m`, grow leftward, those of
/// `s[n/2..]` rightward, so a merge of the two runs reaches the middle.
fn deviationMiddle(comptime T: type, s: []const T, m: T) T {
    const n = s.len;
    var i = n / 2;
    var j = n / 2;
    var prev: T = 0;
    var cur: T = 0;
    for (0..n / 2 + 1) |_| {
        prev = cur;
        if (i > 0 and (j == n or m - s[i - 1] <= s[j] - m)) {
            i -= 1;
            cur = m - s[i];
        } else {
            cur = s[j] - m;
            j += 1;
        }
    }
    return if (n % 2 == 1) cur else midpoint(T, prev, cur);
}
