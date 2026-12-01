//! `medianAbsDeviation`: `median(|x − median(x)|)`, SciPy's
//! `stats.median_abs_deviation` with its default `scale=1.0` (MATLAB's
//! `mad(x, 1)`), by two selections on one copy (#1148, #1163).

const std = @import("std");
const deviation = @import("deviation.zig");
const select = @import("select.zig");

const Allocator = std.mem.Allocator;
const Nan = deviation.Nan;

pub const MadError = error{ EmptyInput, OutOfMemory };

/// `median(|x − median(x)|)` of real `x`, a median of an even count the
/// `midpoint` of the middle two, as `rstd.math.stats.median`; NaN if `x`
/// holds one, unless `nan` omits them (NaN then if all are), and NaN where
/// the median is infinite, as its deviations hold `inf − inf`. Selects on a
/// copy, so `x` is untouched: the median, then the deviations' median, each
/// the order statistics a sort would give, in O(n).
pub fn medianAbsDeviation(allocator: Allocator, comptime T: type, nan: Nan, x: []const T) MadError!T {
    if (@typeInfo(T) != .float) @compileError("rstd.math.kernels.stats.medianAbsDeviation: " ++ @typeName(T) ++ " is not a float type");
    if (x.len == 0) return error.EmptyInput;
    const s = try allocator.alloc(T, x.len);
    defer allocator.free(s);
    var n: usize = 0;
    for (x) |e| {
        if (std.math.isNan(e)) {
            if (nan == .include) return std.math.nan(T);
            continue;
        }
        s[n] = e;
        n += 1;
    }
    if (n == 0) return std.math.nan(T);
    const m = middle(T, s[0..n]);
    if (!std.math.isFinite(m)) return std.math.nan(T);
    // |e − m| rounds as m − e or e − m would
    for (s[0..n]) |*e| e.* = @abs(e.* - m);
    return middle(T, s[0..n]);
}

/// The median of `s`, selected in place.
fn middle(comptime T: type, s: []T) T {
    const n = s.len;
    if (n % 2 == 1) {
        select.selectEach(T, s, &.{n / 2});
        return s[n / 2];
    }
    select.selectEach(T, s, &.{ n / 2 - 1, n / 2 });
    return midpoint(T, s[n / 2 - 1], s[n / 2]);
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
