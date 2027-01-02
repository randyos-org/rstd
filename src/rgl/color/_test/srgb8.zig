//! Tests: the sRGB byte tables against the conversions they stand for.

const std = @import("std");
const rstd = @import("rstd");
const color = rstd.rgl.color;
const srgb8 = rstd.rgl.color.srgb8;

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

test "srgb8: encoding just below and above each rounding threshold" {
    for (0..255) |k| {
        // the linear light from which a channel rounds to byte k + 1, give or take an ulp
        const t = color.gammaDecodeChannel(law, (@as(f32, @floatFromInt(k)) + 0.5) / 255);
        const below = std.math.nextAfter(f32, std.math.nextAfter(f32, t, -1), -1);
        const above = std.math.nextAfter(f32, std.math.nextAfter(f32, t, 2), 2);
        try std.testing.expectEqual(@as(u8, @intCast(k)), srgb8.encode(below));
        try std.testing.expectEqual(@as(u8, @intCast(k + 1)), srgb8.encode(above));
    }
    try std.testing.expectEqual(@as(u8, 0), srgb8.encode(std.math.nan(f32)));
    try std.testing.expectEqual(@as(u8, 0), srgb8.encode(0));
    try std.testing.expectEqual(@as(u8, 255), srgb8.encode(1));
    try std.testing.expectEqual(@as(u8, 255), srgb8.encode(std.math.nextAfter(f32, 1, -1)));
}
