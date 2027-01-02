//! `polyfit` and `polyval`: NumPy's fit, exact recovery, and the errors.

const std = @import("std");
const rstd = @import("rstd");
const poly = rstd.math.linalg.poly;

const testing = std.testing;

test "polyfit: NumPy's docstring fit, exact recovery, polyval of the fit" {
    const al = testing.allocator;
    const io = testing.io;
    const x = [_]f64{ 0, 1, 2, 3, 4, 5 };
    const y = [_]f64{ 0, 0.8, 0.9, 0.1, -0.8, -1 };
    const z = try poly.polyfit(al, io, f64, &x, &y, 3);
    defer al.free(z);
    for ([_]f64{ 0.08703704, -0.81349206, 1.69312169, -0.03968254 }, z) |w, g| try testing.expectApproxEqAbs(w, g, 5e-9);
    // a cubic through more points than it needs comes back exactly
    const c = [_]f64{ 2, -3, 0.5, 7 };
    var cx: [9]f64 = undefined;
    for (&cx, 0..) |*v, i| v.* = @as(f64, @floatFromInt(i)) * 0.5 - 2;
    const cy = try poly.polyval(al, io, f64, &c, &cx);
    defer al.free(cy);
    const fit = try poly.polyfit(al, io, f64, &cx, cy, 3);
    defer al.free(fit);
    for (c, fit) |w, g| try testing.expectApproxEqAbs(w, g, 1e-12);
    // f32, and a degree above the points: the minimum-norm fit still interpolates
    const fx = [_]f32{ -1, 0, 1 };
    const fy = [_]f32{ 1, 0, 1 };
    const over = try poly.polyfit(al, io, f32, &fx, &fy, 4);
    defer al.free(over);
    try testing.expectEqual(5, over.len);
    var back: [3]f32 = undefined;
    try poly.polyvalInto(io, f32, &back, over, &fx);
    for (fy, back) |w, g| try testing.expectApproxEqAbs(w, g, 1e-5);
}

test "polyval, polyfit: values and errors" {
    const al = testing.allocator;
    const io = testing.io;
    // MATLAB's polyval([3 2 1], [5 7 9]): 86 162 262
    const v = try poly.polyval(al, io, f64, &.{ 3, 2, 1 }, &.{ 5, 7, 9 });
    defer al.free(v);
    try testing.expectEqualSlices(f64, &.{ 86, 162, 262 }, v);
    var short: [1]f64 = undefined;
    try testing.expectError(error.SliceTooShort, poly.polyvalInto(io, f64, &short, &.{1}, &.{ 1, 2 }));
    try testing.expectError(error.EmptyInput, poly.polyfit(al, io, f64, &.{}, &.{}, 1));
    try testing.expectError(error.LengthMismatch, poly.polyfit(al, io, f64, &.{ 1, 2 }, &.{1}, 1));
    // all x zero: the higher columns are zero, left unscaled
    const flat = try poly.polyfit(al, io, f64, &.{ 0, 0, 0 }, &.{ 1, 2, 3 }, 1);
    defer al.free(flat);
    try testing.expectApproxEqAbs(2, flat[1], 1e-12);
    try testing.expect(std.math.isFinite(flat[0]));
}
