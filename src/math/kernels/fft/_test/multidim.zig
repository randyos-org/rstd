//! `MultiDimPlan` (#1141) against `transformAxes` over every axis, both
//! directions and every normalization, round trips, rank 1 against `Plan`,
//! and the errors.

const std = @import("std");
const rstd = @import("rstd");
const fft = rstd.math.kernels.fft;
const array = rstd.math.linalg.array;

const testing = std.testing;
const Complex = std.math.Complex;

fn signal(comptime T: type, out: []Complex(T), seed: u64) void {
    var rng = std.Random.DefaultPrng.init(seed);
    for (out) |*x| x.* = .init(@floatCast(rng.random().float(f64) * 2 - 1), @floatCast(rng.random().float(f64) * 2 - 1));
}

fn expectClose(comptime T: type, want: []const Complex(T), got: []const Complex(T), tol: T) !void {
    for (want, got) |w, g| {
        try testing.expectApproxEqAbs(w.re, g.re, tol);
        try testing.expectApproxEqAbs(w.im, g.im, tol);
    }
}

test "MultiDimPlan matches transformAxes over every axis, 2-D and 3-D" {
    const al = testing.allocator;
    const shapes = [_][]const usize{ &.{ 6, 5 }, &.{ 4, 3, 5 }, &.{ 8, 1, 7 } };
    for (shapes) |shape| {
        var plan = try fft.MultiDimPlan(f64).init(al, shape);
        defer plan.deinit(al);
        var a = try array.Array(Complex(f64)).init(al, shape);
        defer a.deinit(al);
        const x = try al.alloc(Complex(f64), a.data.len);
        defer al.free(x);
        signal(f64, x, shape.len);
        const got = try al.alloc(Complex(f64), a.data.len);
        defer al.free(got);
        const scratch = try al.alloc(Complex(f64), plan.scratchLen());
        defer al.free(scratch);
        var axes: [3]u8 = .{ 0, 1, 2 };
        for ([_]fft.Direction{ .forward, .backward }) |dir| for ([_]fft.Normalization{ .backward, .ortho, .forward }) |norm| {
            @memcpy(a.data, x);
            try fft.transformAxes(al, testing.io, a.view(), axes[0..shape.len], dir, norm);
            @memcpy(got, x);
            try plan.transform(testing.io, got, scratch, dir, norm);
            try expectClose(f64, a.data, got, 1e-12);
        };
    }
}

test "MultiDimPlan: round trips in f32 and f64, rank 1 against Plan" {
    const al = testing.allocator;
    inline for (.{ f32, f64 }, .{ 1e-5, 1e-12 }) |T, tol| {
        const shape = [_]usize{ 9, 4, 6 };
        var plan = try fft.MultiDimPlan(T).init(al, &shape);
        defer plan.deinit(al);
        var x: [9 * 4 * 6]Complex(T) = undefined;
        signal(T, &x, 7);
        var y = x;
        const scratch = try al.alloc(Complex(T), plan.scratchLen());
        defer al.free(scratch);
        try plan.transform(testing.io, &y, scratch, .forward, .backward);
        try plan.transform(testing.io, &y, scratch, .backward, .backward);
        try expectClose(T, &x, &y, tol);
    }
    var md = try fft.MultiDimPlan(f64).init(al, &.{12});
    defer md.deinit(al);
    var one = try fft.Plan(f64).init(al, 12);
    defer one.deinit(al);
    var x: [12]Complex(f64) = undefined;
    signal(f64, &x, 11);
    var y = x;
    const s1 = try al.alloc(Complex(f64), @max(md.scratchLen(), one.scratchLen()));
    defer al.free(s1);
    try md.transform(testing.io, &x, s1, .forward, .ortho);
    try one.transform(testing.io, &y, s1, .forward, .{}, .ortho);
    try expectClose(f64, &y, &x, 1e-13);
}

test "MultiDimPlan: an empty shape or axis, short data or scratch" {
    const al = testing.allocator;
    try testing.expectError(error.ZeroLength, fft.MultiDimPlan(f64).init(al, &.{}));
    try testing.expectError(error.ZeroLength, fft.MultiDimPlan(f64).init(al, &.{ 4, 0 }));
    var plan = try fft.MultiDimPlan(f64).init(al, &.{ 4, 5 });
    defer plan.deinit(al);
    var data: [20]Complex(f64) = @splat(.init(0, 0));
    const scratch = try al.alloc(Complex(f64), plan.scratchLen());
    defer al.free(scratch);
    try testing.expectError(error.SliceTooShort, plan.transform(testing.io, data[0..19], scratch, .forward, .backward));
    try testing.expectError(error.SliceTooShort, plan.transform(testing.io, &data, scratch[0 .. scratch.len - 1], .forward, .backward));
}
