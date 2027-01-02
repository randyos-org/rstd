//! `resample`: lengths, a copy at equal rates, slow sinusoids at the new
//! rate, the errors.

const std = @import("std");
const rstd = @import("rstd");
const signal = rstd.math.signal;
const scalar = @import("../../scalar.zig");

const testing = std.testing;

test "resample: a slow sinusoid at the new rate, in the interior" {
    const al = testing.allocator;
    const io = testing.io;
    const f = 0.01;
    var x: [400]f64 = undefined;
    for (&x, 0..) |*v, n| v.* = scalar.sin(2 * std.math.pi * f * @as(f64, @floatFromInt(n)));
    for ([_][2]usize{ .{ 3, 2 }, .{ 2, 5 }, .{ 6, 4 }, .{ 1, 3 } }) |r| {
        const y = try signal.resample(al, io, f64, &x, r[0], r[1]);
        defer al.free(y);
        try testing.expectEqual((x.len * r[0] + r[1] - 1) / r[1], y.len);
        const step = @as(f64, @floatFromInt(r[1])) / @as(f64, @floatFromInt(r[0]));
        // away from the zero-padded ends
        const edge = 40 * r[0] / r[1] + 10;
        for (edge..y.len - edge) |k| {
            const want = scalar.sin(2 * std.math.pi * f * @as(f64, @floatFromInt(k)) * step);
            try testing.expectApproxEqAbs(want, y[k], 5e-3);
        }
    }
}

test "resample: equal rates copy, f32, empty input, the errors" {
    const al = testing.allocator;
    const io = testing.io;
    const x = [_]f32{ 1, -2, 3, 0.5 };
    const same = try signal.resample(al, io, f32, &x, 3, 3);
    defer al.free(same);
    try testing.expectEqualSlices(f32, &x, same);
    const up = try signal.resample(al, io, f32, &x, 2, 1);
    defer al.free(up);
    try testing.expectEqual(8, up.len);
    const none = try signal.resample(al, io, f32, &.{}, 2, 1);
    defer al.free(none);
    try testing.expectEqual(0, none.len);
    try testing.expectError(error.ZeroFactor, signal.resample(al, io, f32, &x, 0, 1));
    try testing.expectError(error.ZeroFactor, signal.resample(al, io, f32, &x, 1, 0));
}
