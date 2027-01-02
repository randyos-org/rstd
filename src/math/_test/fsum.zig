const std = @import("std");
const fsum = @import("../fsum.zig").fsum;

const testing = std.testing;

test "fsum: exact where a plain sum loses digits" {
    try testing.expectEqual(1.0, fsum(&.{ 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1 }));
    try testing.expectEqual(1e-100, fsum(&.{ 1e100, 1e-100, -1e100 }));
    try testing.expectEqual(2.0, fsum(&.{ 1, 1e100, 1, -1e100 }));
    try testing.expectEqual(0.0, fsum(&.{}));
}

test "fsum: halfway cases round to even" {
    // 1 + 2^-53 is halfway between 1 and the next float up
    const half = std.math.floatEps(f64) / 2;
    try testing.expectEqual(1.0, fsum(&.{ 1, half }));
    try testing.expectEqual(1.0 + 2 * std.math.floatEps(f64), fsum(&.{ 1, std.math.floatEps(f64), half }));
    try testing.expectEqual(1.0 + std.math.floatEps(f64), fsum(&.{ 1, half, half * 1e-10 }));
}

test "fsum: infinities and nan" {
    try testing.expect(std.math.isPositiveInf(fsum(&.{ 1, std.math.inf(f64) })));
    try testing.expect(std.math.isNan(fsum(&.{ std.math.inf(f64), -std.math.inf(f64) })));
}
