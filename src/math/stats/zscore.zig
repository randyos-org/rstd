//! `zscore`: each element's distance from the mean in standard deviations,
//! SciPy's `zscore` and MATLAB's, over `moments.zig`'s mean and deviation
//! (#1156).

const std = @import("std");
const moments = @import("moments.zig");
const util = @import("util.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Wide = util.Wide;
const Elem = util.Elem;
const to = util.to;
const checkReal = util.checkReal;
const checkFloat = util.checkFloat;
const Normalize = moments.Normalize;
const MomentOptions = moments.MomentOptions;

pub const ZscoreError = moments.MomentError || Allocator.Error;
pub const ZscoreIntoError = moments.MomentError || error{SliceTooShort};

/// `(x − mean) / stdDev` for real `xs`, a new slice of `R` the caller owns:
/// SciPy's `zscore` (its `ddof=0` is `.population`) and MATLAB's (its flag 0
/// is `.sample`). NaN everywhere where the elements are all equal, as SciPy
/// tells it: `stdDev <= |eps · mean|` (`scipy/stats/_stats_py.py`, v1.18.1,
/// `zmap`). NaNs propagate.
pub fn zscore(allocator: Allocator, io: Io, comptime R: type, xs: anytype, normalize: Normalize) ZscoreError![]R {
    return zscoreWith(allocator, io, R, xs, normalize, .{});
}

/// `zscore`, the moments summed and with NaNs as `options` says; an omitted
/// NaN keeps a NaN in its place, as SciPy's `nan_policy="omit"`.
pub fn zscoreWith(allocator: Allocator, io: Io, comptime R: type, xs: anytype, normalize: Normalize, options: MomentOptions) ZscoreError![]R {
    if (xs.len == 0) return error.EmptyInput;
    const out = try allocator.alloc(R, xs.len);
    errdefer allocator.free(out);
    zscoreIntoWith(io, R, out, xs, normalize, options) catch |e| switch (e) {
        error.SliceTooShort => unreachable,
        error.EmptyInput, error.Canceled => |f| return f,
    };
    return out;
}

/// `zscore` into `out[0..xs.len]`.
pub fn zscoreInto(io: Io, comptime R: type, out: []R, xs: anytype, normalize: Normalize) ZscoreIntoError!void {
    return zscoreIntoWith(io, R, out, xs, normalize, .{});
}

/// `zscoreWith` into `out[0..xs.len]`.
pub fn zscoreIntoWith(io: Io, comptime R: type, out: []R, xs: anytype, normalize: Normalize, options: MomentOptions) ZscoreIntoError!void {
    const E = Elem(@TypeOf(xs));
    comptime checkReal(E);
    comptime checkFloat(R);
    if (out.len < xs.len) return error.SliceTooShort;
    const m = try moments.meanWith(io, R, xs, options);
    const sd = try moments.stdDevWith(io, R, xs, normalize, options);
    const W = Wide(R);
    const mw: W = m;
    const sw: W = sd;
    if (sd <= @abs(std.math.floatEps(R) * m)) {
        @memset(out[0..xs.len], std.math.nan(R));
        return;
    }
    for (out[0..xs.len], xs) |*z, x| z.* = @floatCast((to(W, x) - mw) / sw);
}
