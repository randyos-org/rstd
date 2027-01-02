//! Inverse trigonometric functions that forgive rounding: arguments a little
//! past [-1, 1] are clamped, and `atan2` of a zero `x` is zero.

const std = @import("std");
const scalar = @import("scalar.zig");

/// The argument is farther past [-1, 1] than rounding explains (past 1.1).
pub const TrigError = error{OutOfRange};

/// `acos(x)`, with `x` clamped to [-1, 1].
pub fn arccos(x: anytype) TrigError!@TypeOf(x) {
    if (x > 1.1 or x < -1.1) return error.OutOfRange;
    return std.math.acos(std.math.clamp(x, -1, 1));
}

/// `asin(x)`, with `x` clamped to [-1, 1].
pub fn arcsin(x: anytype) TrigError!@TypeOf(x) {
    if (x > 1.1 or x < -1.1) return error.OutOfRange;
    return std.math.asin(std.math.clamp(x, -1, 1));
}

/// `atan2(y, x)`, or zero when `x` is zero.
pub fn atan2(y: anytype, x: @TypeOf(y)) @TypeOf(y) {
    const s, const denom = scalar.safeDivideArgs(x);
    return std.math.atan2(s * y, denom);
}
