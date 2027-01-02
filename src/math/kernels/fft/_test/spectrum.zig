//! The spectrum helpers (#1139) against NumPy's documented examples, even
//! and odd `n`, the shifts' round trip and a short `out`.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;

const testing = std.testing;

fn expectClose(want: []const f64, got: []const f64) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectApproxEqAbs(w, g, 1e-14);
}

test "binFrequencies and realBinFrequencies: NumPy's examples, even and odd n" {
    // `np.fft.fftfreq(8, d=0.1)` and `rfftfreq`
    var f8: [8]f64 = undefined;
    try fft.binFrequencies(f64, 8, 0.1, &f8);
    try expectClose(&.{ 0, 1.25, 2.5, 3.75, -5, -3.75, -2.5, -1.25 }, &f8);
    var r8: [5]f64 = undefined;
    try fft.realBinFrequencies(f64, 8, 0.1, &r8);
    try expectClose(&.{ 0, 1.25, 2.5, 3.75, 5 }, &r8);
    var f5: [5]f64 = undefined;
    try fft.binFrequencies(f64, 5, 1, &f5);
    try expectClose(&.{ 0, 0.2, 0.4, -0.4, -0.2 }, &f5);
    var r5: [3]f64 = undefined;
    try fft.realBinFrequencies(f64, 5, 1, &r5);
    try expectClose(&.{ 0, 0.2, 0.4 }, &r5);
    // `out` longer than needed: the rest untouched
    var long: [3]f32 = @splat(7);
    try fft.binFrequencies(f32, 1, 2, &long);
    try testing.expectEqualSlices(f32, &.{ 0, 7, 7 }, &long);
    try fft.binFrequencies(f32, 0, 1, long[0..0]);
    try testing.expectError(error.SliceTooShort, fft.binFrequencies(f64, 8, 1, f5[0..]));
    try testing.expectError(error.SliceTooShort, fft.realBinFrequencies(f64, 8, 1, r5[0..]));
}

test "centerZeroFrequency and uncenterZeroFrequency: NumPy's example, odd n, round trips" {
    // `np.fft.fftshift(np.fft.fftfreq(10, 0.1))`
    var x: [10]f64 = undefined;
    try fft.binFrequencies(f64, 10, 0.1, &x);
    fft.centerZeroFrequency(f64, &x);
    try expectClose(&.{ -5, -4, -3, -2, -1, 0, 1, 2, 3, 4 }, &x);
    fft.uncenterZeroFrequency(f64, &x);
    try expectClose(&.{ 0, 1, 2, 3, 4, -5, -4, -3, -2, -1 }, &x);
    var odd = [_]i32{ 0, 1, 2, -2, -1 };
    fft.centerZeroFrequency(i32, &odd);
    try testing.expectEqualSlices(i32, &.{ -2, -1, 0, 1, 2 }, &odd);
    fft.uncenterZeroFrequency(i32, &odd);
    try testing.expectEqualSlices(i32, &.{ 0, 1, 2, -2, -1 }, &odd);
    var none: [0]u8 = .{};
    fft.centerZeroFrequency(u8, &none);
    var one = [_]u8{9};
    fft.uncenterZeroFrequency(u8, &one);
    try testing.expectEqual(@as(u8, 9), one[0]);
}
