//! Spans of seconds as days, hours, minutes, and seconds. Each function takes
//! scalars or `@Vector`s alike (`rstd.math.lanes`) and returns that shape.

const std = @import("std");
const rstd = @import("rstd");
const divmod = rstd.math.divmod;
const round = rstd.math.round;
const lanes = rstd.math.lanes;
const Real = lanes.Real;
const splat = lanes.splat;
const day2sec = rstd.units.day2sec;
const hr2sec = rstd.units.hr2sec;
const min2sec = rstd.units.min2sec;

/// `sign` (1 or -1) times the span of `d`, `h`, `m`, and `s`.
pub fn dhmsToSec(d: anytype, h: Real(@TypeOf(d)), m: Real(@TypeOf(d)), s: Real(@TypeOf(d)), sign: Real(@TypeOf(d))) Real(@TypeOf(d)) {
    const F = Real(@TypeOf(d));
    return sign * (s + splat(F, min2sec) * m + splat(F, hr2sec) * h + splat(F, day2sec) * @as(F, d));
}

/// Days, hours, minutes, and seconds of |`x`| seconds, and the sign of `x`
/// (1 or -1); the seconds are rounded to `sec_digits` decimals when given,
/// before the split, so a rounded minute carries into every field.
pub fn secToDhms(x: anytype, sec_digits: ?u8) Dhms(Real(@TypeOf(x))) {
    const F = Real(@TypeOf(x));
    const I = lanes.I64(F);
    const xf: F = x;
    const sign = splat(I, 1) - splat(I, 2) * lanes.ofBool(i64, xf < splat(F, 0));
    const scalar = splat(F, std.math.pow(f64, 10, @floatFromInt(sec_digits orelse 0)));
    var tmp = @abs(xf) * scalar;
    if (sec_digits != null) tmp = round(tmp);
    const d, tmp = divmod(tmp, splat(F, day2sec) * scalar);
    const h, tmp = divmod(tmp, splat(F, hr2sec) * scalar);
    const m, tmp = divmod(tmp, splat(F, min2sec) * scalar);
    const s = tmp / scalar;
    return .{ @intFromFloat(d), @intFromFloat(h), @intFromFloat(m), s, sign };
}

/// Days, hours, minutes (`i64` lanes), seconds, and sign of `F` seconds.
pub fn Dhms(comptime F: type) type {
    const I = lanes.I64(F);
    return struct { I, I, I, F, I };
}

test {
    _ = @import("_test/dhms.zig");
}
