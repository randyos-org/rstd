//! The whole-signal `convolve` and `correlate` against NumPy's values.

const std = @import("std");
const rstd = @import("rstd");
const signal = rstd.math.signal;

const convolve = signal.convolve;
const convolveWith = signal.convolveWith;
const correlate = signal.correlate;
const correlateWith = signal.correlateWith;

const testing = std.testing;

test "convolve, correlate: NumPy's values in every mode, complex, the errors" {
    const al = testing.allocator;
    const io = testing.io;
    const a = [_]f64{ 1, 2, 3 };
    const v = [_]f64{ 0, 1, 0.5 };
    const full = try convolve(al, io, f64, &a, &v);
    defer al.free(full);
    try testing.expectEqualSlices(f64, &.{ 0, 1, 2.5, 4, 1.5 }, full);
    const same = try convolveWith(al, io, f64, &a, &v, .{ .mode = .same });
    defer al.free(same);
    try testing.expectEqualSlices(f64, &.{ 1, 2.5, 4 }, same);
    const valid = try correlateWith(al, io, f64, &a, &v, .{ .mode = .valid });
    defer al.free(valid);
    try testing.expectEqualSlices(f64, &.{3.5}, valid);
    const corr = try correlate(al, io, f64, &a, &v);
    defer al.free(corr);
    try testing.expectEqualSlices(f64, &.{ 0.5, 2, 3.5, 3, 0 }, corr);
    const C = std.math.Complex(f64);
    const z = try correlate(al, io, C, &.{ .init(1, 1), .init(2, 0), .init(3, -1) }, &.{ .init(0, 0), .init(1, 0), .init(0, 0.5) });
    defer al.free(z);
    try testing.expect(z[0].re == 0.5 and z[0].im == -0.5 and z[3].re == 3 and z[3].im == -1);
    // longer h: the same lengths
    const long = try convolveWith(al, io, f64, &v, &.{ 1, 2, 3, 4, 5 }, .{ .mode = .valid });
    defer al.free(long);
    try testing.expectEqual(3, long.len);
    try testing.expectError(error.EmptyInput, convolve(al, io, f64, &.{}, &v));
    try testing.expectError(error.EmptyInput, correlate(al, io, f64, &a, &.{}));
}
