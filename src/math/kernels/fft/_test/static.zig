//! `StaticPlan` and `StaticRealPlan` (`../static_plan.zig`) against `Plan`
//! and `RealPlan` on rstd's own transforms, bit for bit: every path (mixed
//! radix, the generic passes, Bluestein's, pffft's), batches and errors.

const std = @import("std");
const rstd = @import("rstd");
const bitwise = @import("../../blas/_test/bitwise.zig");
const fft = rstd.math.kernels.fft;

const testing = std.testing;
const Complex = std.math.Complex;

/// The sizes, each with the path `Plan` and `RealPlan` take: radix 2 to 11,
/// past 11 the generic pass (13, 97), Bluestein's (211), pffft's for f32
/// (16, 48 complex; 32, 96 real).
const sizes = [_]usize{ 1, 2, 3, 4, 5, 6, 7, 8, 11, 12, 13, 16, 30, 32, 48, 96, 97, 128, 211, 360 };

fn signal(comptime T: type, out: []T, seed: u64) void {
    var rng = std.Random.DefaultPrng.init(seed);
    for (out) |*x| x.* = @floatCast(rng.random().float(f64) * 2 - 1);
}

fn floats(comptime T: type, v: []Complex(T)) []T {
    return @as([*]T, @ptrCast(v.ptr))[0 .. 2 * v.len];
}

/// Whether comptime `f80` division gives the run time's bits. A compiler
/// built for a non-x86 host divides `f80` at comptime in compiler-rt's
/// `__divxf3`, which misrounds (issue #1061), while x87 code rounds right,
/// so a static plan's twiddles miss a run-time plan's there: x86_64 built on
/// the M6 and run under Rosetta 2 (issue #982). `0.25π / 12` is one such
/// quotient, the angle of `twiddle.zig` at n = 12.
fn f80DivisionAgrees() bool {
    const at_comptime: f80 = comptime 0.25 * std.math.pi / @as(f80, 12);
    var n: f80 = 12;
    std.mem.doNotOptimizeAway(&n);
    const at_run_time = 0.25 * std.math.pi / n;
    return @as(u80, @bitCast(at_comptime)) == @as(u80, @bitCast(at_run_time));
}

fn expectBits(comptime T: type, want: []const T, got: []const T) !void {
    const U = @Int(.unsigned, @bitSizeOf(T));
    for (want, got) |w, g| try testing.expectEqual(@as(U, @bitCast(w)), @as(U, @bitCast(g)));
}

/// A batch of 3, every other element: both plans, both directions, every
/// normalization, out of place and in place.
fn checkComplex(comptime T: type, comptime n: usize) !void {
    const al = testing.allocator;
    const static: fft.StaticPlan(n, T) = .{};
    var plan = try fft.Plan(T).init(al, n);
    defer plan.deinit(al);
    try testing.expect(!plan.routed());
    try testing.expectEqual(plan.scratchLen(), static.scratchLen());
    const layout: fft.BatchLayout = .{ .count = 3, .stride = 2 };
    const len = 6 * n;
    const scratch = try al.alloc(Complex(T), 2 * plan.scratchLen());
    defer al.free(scratch);
    const in = try al.alloc(Complex(T), len);
    defer al.free(in);
    const want = try al.alloc(Complex(T), len);
    defer al.free(want);
    const got = try al.alloc(Complex(T), len);
    defer al.free(got);
    signal(T, floats(T, in), n);
    inline for (.{ .forward, .backward }) |dir| {
        inline for (.{ .backward, .ortho, .forward }) |norm| {
            @memset(floats(T, want), 0);
            @memset(floats(T, got), 0);
            try plan.transformInto(testing.io, want, in, scratch, dir, .{ .in = layout, .out = layout }, norm);
            try static.transformInto(testing.io, got, in, scratch, dir, .{ .in = layout, .out = layout }, norm);
            try expectBits(T, floats(T, want), floats(T, got));
            @memcpy(want, in);
            try plan.transform(testing.io, want, scratch, dir, layout, norm);
            @memcpy(got, in);
            try static.transform(testing.io, got, scratch, dir, layout, norm);
            try expectBits(T, floats(T, want), floats(T, got));
        }
    }
}

/// Three strided channels, as `checkComplex`, forward and back.
fn checkReal(comptime T: type, comptime n: usize) !void {
    const al = testing.allocator;
    const static: fft.StaticRealPlan(n, T) = .{};
    var plan = try fft.RealPlan(T).init(al, n);
    defer plan.deinit(al);
    try testing.expect(!plan.routed());
    try testing.expectEqual(plan.scratchLen(), static.scratchLen());
    const m = n / 2 + 1;
    const real_layout: fft.BatchLayout = .{ .count = 3, .stride = 2 };
    const half_layout: fft.BatchLayout = .{ .count = 3, .stride = 2 };
    const scratch = try al.alloc(T, 2 * plan.scratchLen());
    defer al.free(scratch);
    const x = try al.alloc(T, 6 * n);
    defer al.free(x);
    const want_h = try al.alloc(Complex(T), 6 * m);
    defer al.free(want_h);
    const got_h = try al.alloc(Complex(T), 6 * m);
    defer al.free(got_h);
    const want_x = try al.alloc(T, 6 * n);
    defer al.free(want_x);
    const got_x = try al.alloc(T, 6 * n);
    defer al.free(got_x);
    signal(T, x, n);
    const fwd: fft.BatchLayouts = .{ .in = real_layout, .out = half_layout };
    const bwd: fft.BatchLayouts = .{ .in = half_layout, .out = real_layout };
    inline for (.{ .backward, .ortho, .forward }) |norm| {
        @memset(floats(T, want_h), 0);
        @memset(floats(T, got_h), 0);
        try plan.forward(testing.io, want_h, x, scratch, fwd, norm);
        try static.forward(testing.io, got_h, x, scratch, fwd, norm);
        try expectBits(T, floats(T, want_h), floats(T, got_h));
        @memset(want_x, 0);
        @memset(got_x, 0);
        try plan.backward(testing.io, want_x, want_h, scratch, bwd, norm);
        try static.backward(testing.io, got_x, want_h, scratch, bwd, norm);
        try expectBits(T, want_x, got_x);
    }
}

test "StaticPlan has Plan's bits: every path, a strided batch, in place" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    // rstd's own, not vDSP's
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    inline for (.{ f32, f64 }) |T| {
        inline for (sizes) |n| try checkComplex(T, n);
    }
    inline for (.{ f16, f80, f128 }) |T| {
        if (T != f80 or f80DivisionAgrees()) {
            inline for (.{ 1, 12, 13, 30 }) |n| try checkComplex(T, n);
        }
    }
}

test "StaticRealPlan has RealPlan's bits: every path, strided channels, both ways" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    inline for (.{ f32, f64 }) |T| {
        inline for (sizes) |n| try checkReal(T, n);
    }
    inline for (.{ f16, f80, f128 }) |T| {
        if (T != f80 or f80DivisionAgrees()) {
            inline for (.{ 1, 12, 13, 30 }) |n| try checkReal(T, n);
        }
    }
}

test "StaticRealPlan: the unordered forms as RealPlan's, at pffft's sizes and types only" {
    const al = testing.allocator;
    const n = 96;
    const static: fft.StaticRealPlan(n, f32) = .{};
    var plan = try fft.RealPlan(f32).init(al, n);
    defer plan.deinit(al);
    const scratch = try al.alloc(f32, plan.scratchLen());
    defer al.free(scratch);
    var a: [n]f32 = undefined;
    var b: [n]f32 = undefined;
    signal(f32, &a, 1);
    signal(f32, &b, 2);
    var want: [n]f32 = undefined;
    var got: [n]f32 = undefined;
    var fb: [n]f32 = undefined;
    try plan.forwardUnordered(&want, &a, scratch);
    try static.forwardUnordered(&got, &a, scratch);
    try expectBits(f32, &want, &got);
    try static.forwardUnordered(&fb, &b, scratch);
    var acc_want: [n]f32 = @splat(0);
    var acc_got: [n]f32 = @splat(0);
    try plan.convolveAccumulate(&acc_want, &want, &fb, 1.0 / @as(f32, n));
    try static.convolveAccumulate(&acc_got, &got, &fb, 1.0 / @as(f32, n));
    try expectBits(f32, &acc_want, &acc_got);
    try plan.backwardUnordered(&want, &acc_want, scratch);
    try static.backwardUnordered(&got, &acc_got, scratch);
    try expectBits(f32, &want, &got);

    const other: fft.StaticRealPlan(30, f32) = .{};
    try testing.expectError(error.UnsupportedSize, other.forwardUnordered(&got, &a, scratch));
    const half: fft.StaticRealPlan(n, f16) = .{};
    var d: [n]f16 = undefined;
    try testing.expectError(error.UnsupportedType, half.forwardUnordered(&d, &d, &d));
}

test "StaticPlan and StaticRealPlan: short scratch or data, and a count mismatch" {
    const n = 8;
    const static: fft.StaticPlan(n, f64) = .{};
    var scratch: [2 * n]Complex(f64) = undefined;
    try testing.expect(static.scratchLen() <= scratch.len);
    var data: [2 * n]Complex(f64) = @splat(.init(0, 0));
    try testing.expectError(error.SliceTooShort, static.transform(testing.io, &data, scratch[0 .. static.scratchLen() - 1], .forward, .{}, .backward));
    try testing.expectError(error.SliceTooShort, static.transform(testing.io, data[0 .. n - 1], &scratch, .forward, .{}, .backward));
    try testing.expectError(error.SliceTooShort, static.transform(testing.io, &data, &scratch, .forward, .{ .count = 3 }, .backward));
    try static.transform(testing.io, &data, &scratch, .forward, .{ .count = 2 }, .backward);
    try testing.expectError(error.CountMismatch, static.transformInto(testing.io, &data, &data, &scratch, .forward, .{ .in = .{ .count = 2 } }, .backward));

    const real: fft.StaticRealPlan(n, f64) = .{};
    var rs: [2 * n]f64 = undefined;
    var x: [n]f64 = @splat(0);
    var h: [n / 2 + 1]Complex(f64) = undefined;
    try testing.expectError(error.SliceTooShort, real.forward(testing.io, &h, &x, rs[0 .. real.scratchLen() - 1], .{}, .backward));
    try testing.expectError(error.SliceTooShort, real.forward(testing.io, h[0 .. n / 2], &x, &rs, .{}, .backward));
    try testing.expectError(error.CountMismatch, real.backward(testing.io, &x, &h, &rs, .{ .out = .{ .count = 0 } }, .backward));
    try real.forward(testing.io, &h, &x, &rs, .{}, .backward);
    try real.backward(testing.io, &x, &h, &rs, .{}, .backward);
}
