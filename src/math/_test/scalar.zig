//! Tests of the division, wrapping, root, sign, and component helpers of
//! `../scalar.zig`, and of `../trig.zig`.

const std = @import("std");
const rstd = @import("rstd");
const scalar = @import("../scalar.zig");
const trig = rstd.math.trig;

test "safe division gives zero for a zero denominator" {
    try std.testing.expectEqual(@as(f64, 0), scalar.safeDivide(@as(f64, 3), 0));
    try std.testing.expectEqual(@as(f64, 1.5), scalar.safeDivide(@as(f64, 3), 2));
    try std.testing.expectEqual(@as(f64, -2), scalar.floorDivide(@as(f64, -3), 2));
    try std.testing.expectEqual(@as(f64, -1), scalar.ceilDivide(@as(f64, -3), 2));
    try std.testing.expectEqual(@as(f64, 2), scalar.ceilDivide(@as(f64, 3), 2));
    try std.testing.expectEqual(@as(f64, 0), scalar.floorDivide(@as(f64, 3), 0));
}

test "angles wrap to one revolution" {
    const pi = std.math.pi;
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), scalar.wrapAngle(@as(f64, 0.5 + 4 * pi), true), 1e-14);
    try std.testing.expectApproxEqAbs(@as(f64, 2 * pi - 0.5), scalar.wrapAngle(@as(f64, -0.5), true), 1e-14);
    try std.testing.expectApproxEqAbs(@as(f64, -0.5), scalar.wrapAngle(@as(f64, -0.5 - 2 * pi), false), 1e-14);
    try std.testing.expectApproxEqAbs(@as(f64, -pi), scalar.wrapAngle(@as(f64, pi), false), 1e-14);
}

test "floored division with its remainder" {
    try std.testing.expectEqual(.{ @as(f64, -2), @as(f64, 0.5) }, scalar.divmod(@as(f64, -1.5), 1));
    try std.testing.expectEqual(.{ @as(i64, -3), @as(i64, 2) }, scalar.divmod(@as(i64, -7), 3));
}

test "cube roots of negatives and signs" {
    try std.testing.expectEqual(@as(f64, -3), std.math.cbrt(@as(f64, -27)));
    try std.testing.expectEqual(@as(f64, 2), std.math.cbrt(@as(f64, 8)));
    try std.testing.expectEqual(@as(f64, 0), scalar.sign(@as(f64, 0), false));
    try std.testing.expectEqual(@as(f64, 1), scalar.sign(@as(f64, 0), true));
    try std.testing.expectEqual(@as(f64, -1), scalar.sign(@as(f64, -2), false));
}

test "inverse trigonometric functions clamp small overshoots" {
    try std.testing.expectEqual(@as(f64, 0), try trig.arccos(@as(f64, 1 + 1e-12)));
    try std.testing.expectEqual(@as(f64, std.math.pi / 2.0), try trig.arcsin(@as(f64, 1.05)));
    try std.testing.expectError(error.OutOfRange, trig.arccos(@as(f64, 1.2)));
    try std.testing.expectEqual(@as(f64, 0), trig.atan2(@as(f64, 1), 0));
    try std.testing.expectApproxEqAbs(@as(f64, 3 * std.math.pi / 4.0), trig.atan2(@as(f64, 1), -1), 1e-15);
}
