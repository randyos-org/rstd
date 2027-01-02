//! `medianAbsDeviation`: `median(|x − median(x)|)`, SciPy's
//! `stats.median_abs_deviation` with its default `scale=1.0` (MATLAB's
//! `mad(x, 1)`): over one sorted copy below `select_from` elements (#1148),
//! else by two selections on one copy (#1163, #1240).

const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const sort = rstd.sort;
const deviation = @import("deviation.zig");
const select = @import("select.zig");

const Allocator = std.mem.Allocator;
const Nan = deviation.Nan;

pub const MadError = error{ EmptyInput, OutOfMemory };

/// The count, NaNs omitted, from which the two selections run instead of the
/// sort: on Apple's arm64 (the M6, one thread) the sort ran 1.03 to 2.2
/// times as fast below 320, the selections 1.10 to 1.32 times from 320 to
/// 1000 but 0.93 at 512 (issue #1240); everywhere else the selections, which
/// won at every n from 8 on the Intel Mac (1.03 to 1.97 times, #1240).
pub const select_from: usize = if (sysinfo.target.cpu.arch == .aarch64 and sysinfo.target.os.tag.isDarwin()) 320 else 0;

/// `median(|x − median(x)|)` of real `x`, a median of an even count the
/// `midpoint` of the middle two, as `rstd.math.stats.median`; NaN if `x`
/// holds one, unless `nan` omits them (NaN then if all are), and NaN where
/// the median is infinite, as its deviations hold `inf − inf`. Works on a
/// copy, so `x` is untouched: sorted below `select_from` elements, else the
/// median and then the deviations' median selected, in O(n); both take the
/// order statistics a sort gives, so the bits are the same.
pub fn medianAbsDeviation(allocator: Allocator, comptime T: type, nan: Nan, x: []const T) MadError!T {
    return medianAbsDeviationFrom(allocator, T, nan, x, select_from);
}

/// `medianAbsDeviation`, selecting from `from` elements (NaNs omitted) on,
/// so tests reach both paths.
pub fn medianAbsDeviationFrom(allocator: Allocator, comptime T: type, nan: Nan, x: []const T, from: usize) MadError!T {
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
    const v = s[0..n];
    if (n < from) {
        sort.sort(T, v, .ascend);
        const m = sortedMiddle(T, v);
        if (!std.math.isFinite(m)) return std.math.nan(T);
        return deviationMiddle(T, v, m);
    }
    const m = middle(T, v);
    if (!std.math.isFinite(m)) return std.math.nan(T);
    // |e − m| rounds as m − e or e − m would
    for (v) |*e| e.* = @abs(e.* - m);
    return middle(T, v);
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

/// The median of the sorted `s`.
fn sortedMiddle(comptime T: type, s: []const T) T {
    const n = s.len;
    return if (n % 2 == 1) s[n / 2] else midpoint(T, s[n / 2 - 1], s[n / 2]);
}

/// The median of `|s − m|` for the sorted `s` and its median `m`: the
/// deviations of `s[0..n/2]`, all at most `m`, grow leftward, those of
/// `s[n/2..]` rightward, so a merge of the two runs reaches the middle.
/// `@abs` gives a zero deviation the selection's sign.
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
            cur = @abs(m - s[i]);
        } else {
            cur = @abs(s[j] - m);
            j += 1;
        }
    }
    return if (n % 2 == 1) cur else midpoint(T, prev, cur);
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
