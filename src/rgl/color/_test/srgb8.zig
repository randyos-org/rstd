//! Tests: the sRGB byte tables against the conversions they stand for.

const std = @import("std");
const color = @import("../__root__.zig");
const srgb8 = @import("../srgb8.zig");

const law = color.SrgbStd.gamma_law;

test "srgb8: every byte decodes as the conversion does and encodes back to itself" {
    for (0..256) |i| {
        const b: u8 = @intCast(i);
        const l = color.gammaDecodeChannel(law, @as(f32, @floatFromInt(i)) / 255);
        try std.testing.expectEqual(l, srgb8.decode(b));
        try std.testing.expectEqual(b, srgb8.encode(l));
    }
}

test "srgb8: encoding rounds as the conversion does, clamped" {
    var x: f32 = -0.01;
    while (x < 1.01) : (x += 0.000137) {
        try std.testing.expectEqual(color.floatToByte(color.gammaEncodeChannel(law, x)), srgb8.encode(x));
    }
    try std.testing.expectEqual(@as(u8, 0), srgb8.encode(-std.math.inf(f32)));
    try std.testing.expectEqual(@as(u8, 255), srgb8.encode(std.math.inf(f32)));
}
