//! `filter` and `filterWith`: a difference equation, a stream in pieces.

const std = @import("std");
const rstd = @import("rstd");
const signal = rstd.math.signal;

const testing = std.testing;

test "filter: a one-section low-pass against its difference equation" {
    const al = testing.allocator;
    const S = signal.BiquadSection(f64);
    // y[n] = 0.25 x[n] + 0.5 x[n - 1] + 0.25 x[n - 2] + 0.3 y[n - 1] - 0.1 y[n - 2]
    const sos = [_]S{.{ .b0 = 0.25, .b1 = 0.5, .b2 = 0.25, .a1 = -0.3, .a2 = 0.1 }};
    var x: [12]f64 = @splat(0);
    x[0] = 1;
    x[5] = -2;
    const y = try signal.filter(al, f64, &sos, &x);
    defer al.free(y);
    var want: [12]f64 = undefined;
    for (0..x.len) |n| {
        var v = 0.25 * x[n];
        if (n >= 1) v += 0.5 * x[n - 1] + 0.3 * want[n - 1];
        if (n >= 2) v += 0.25 * x[n - 2] - 0.1 * want[n - 2];
        want[n] = v;
    }
    for (want, y) |w, g| try testing.expectApproxEqAbs(w, g, 1e-15);
}

test "filterWith: a stream in pieces through the state equals one call" {
    const al = testing.allocator;
    const S = signal.BiquadSection(f32);
    const sos = [_]S{ .{ .b0 = 0.2, .b1 = 0.4, .b2 = 0.2, .a1 = -0.3, .a2 = 0.1 }, .{ .b0 = 1, .b1 = -0.5, .b2 = 0.25, .a1 = 0.2, .a2 = -0.05 } };
    var x: [40]f32 = undefined;
    for (&x, 0..) |*v, i| v.* = @sin(@as(f32, @floatFromInt(i)) * 0.7);
    const whole = try signal.filter(al, f32, &sos, &x);
    defer al.free(whole);
    var state: [4]f32 = @splat(0);
    const a = try signal.filterWith(al, f32, &sos, x[0..17], .{ .state = &state });
    defer al.free(a);
    const b = try signal.filterWith(al, f32, &sos, x[17..], .{ .state = &state });
    defer al.free(b);
    try testing.expectEqualSlices(f32, whole[0..17], a);
    try testing.expectEqualSlices(f32, whole[17..], b);
    try testing.expectError(error.LengthMismatch, signal.filterWith(al, f32, &sos, &x, .{ .state = state[0..2] }));
}
