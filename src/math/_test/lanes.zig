//! Tests of `../lanes.zig`.

const std = @import("std");
const rstd = @import("rstd");
const lanes = rstd.math.lanes;

const V = @Vector(3, f64);

test "lanes: shapes and masks of scalars and vectors" {
    try std.testing.expectEqual(@Vector(3, i64), lanes.Like(V, i64));
    try std.testing.expectEqual(i64, lanes.Like(f64, i64));
    try std.testing.expectEqual(@Vector(3, i64), lanes.I64(V));
    try std.testing.expectEqual(f64, lanes.F64(comptime_int));
    try std.testing.expectEqual(@Vector(2, f64), lanes.F64(@Vector(2, i64)));
    try std.testing.expectEqual(f64, lanes.Real(comptime_int));
    try std.testing.expectEqual(i64, lanes.Int(comptime_int));
    try std.testing.expectEqual(V{ 2, 2, 2 }, lanes.splat(V, 2));
    try std.testing.expectEqual(2.0, lanes.splat(f64, 2));
    try std.testing.expect(lanes.isFloat(V) and lanes.isFloat(f32) and !lanes.isFloat(@Vector(2, i64)));
    const x: V = .{ -1, 0, 1 };
    try std.testing.expectEqual(V{ 1, 0, 0 }, lanes.ofBool(f64, x < lanes.splat(V, 0)));
    try std.testing.expectEqual(@as(i64, 1), lanes.ofBool(i64, true));
    try std.testing.expect(lanes.any(x > lanes.splat(V, 0)));
    try std.testing.expect(!lanes.any(x > lanes.splat(V, 1)));
}
