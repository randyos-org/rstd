//! `transformAxes` and `realForwardAxes` (`../axes.zig`) against an N-d DFT
//! by its definition, views with permuted and negative strides, the worker
//! count, `RealPlan` along one axis, and the errors.

const std = @import("std");
const rstd = @import("rstd");
const bitwise = @import("../../blas/_test/bitwise.zig");
const fft = rstd.math.kernels.fft;
const scalar = @import("../../../scalar.zig");
const array = rstd.math.linalg.array;

const testing = std.testing;
const Complex = std.math.Complex;
const Io = std.Io;

fn signal(comptime T: type, out: []T, seed: u64) void {
    var rng = std.Random.DefaultPrng.init(seed);
    for (out) |*x| x.* = @floatCast(rng.random().float(f64) * 2 - 1);
}

fn floats(comptime T: type, v: []Complex(T)) []T {
    return @as([*]T, @ptrCast(v.ptr))[0 .. 2 * v.len];
}

fn expectBits(comptime T: type, want: []const T, got: []const T) !void {
    const U = @Int(.unsigned, @bitSizeOf(T));
    for (want, got) |w, g| try testing.expectEqual(@as(U, @bitCast(w)), @as(U, @bitCast(g)));
}

/// The DFT of the contiguous `x` (`dims`) along `axes` at once, in f64,
/// unscaled.
fn directDft(comptime T: type, out: []Complex(f64), x: []const Complex(T), dims: []const usize, axes: []const u8, sign: f64) void {
    const rank = dims.len;
    var idx: [array.max_rank]usize = @splat(0);
    for (out, 0..) |*o, p| {
        var r = p;
        for (0..rank) |d| {
            idx[d] = r % dims[d];
            r /= dims[d];
        }
        var acc: Complex(f64) = .init(0, 0);
        for (x, 0..) |xv, q| {
            var s = q;
            var angle: f64 = 0;
            var same = true;
            for (0..rank) |d| {
                const j = s % dims[d];
                s /= dims[d];
                if (std.mem.indexOfScalar(u8, axes, @intCast(d)) != null) {
                    angle += sign * 2 * std.math.pi * @as(f64, @floatFromInt((j * idx[d]) % dims[d])) / @as(f64, @floatFromInt(dims[d]));
                } else if (j != idx[d]) same = false;
            }
            if (!same) continue;
            const w: Complex(f64) = .init(scalar.cos(angle), scalar.sin(angle));
            acc = acc.add(w.mul(.init(@floatCast(xv.re), @floatCast(xv.im))));
        }
        o.* = acc;
    }
}

test "transformAxes matches the N-d DFT: two of three axes, both directions, every normalization" {
    const al = testing.allocator;
    const dims = [_]usize{ 4, 3, 5 };
    const axes = [_]u8{ 2, 0 };
    var a = try array.Array(Complex(f64)).init(al, &dims);
    defer a.deinit(al);
    const x = try al.alloc(Complex(f64), a.data.len);
    defer al.free(x);
    signal(f64, floats(f64, x), 1);
    const want = try al.alloc(Complex(f64), a.data.len);
    defer al.free(want);
    for ([_]fft.Direction{ .forward, .backward }) |dir| {
        directDft(f64, want, x, &dims, &axes, if (dir == .forward) -1 else 1);
        for ([_]fft.Normalization{ .backward, .ortho, .forward }) |norm| {
            const n: f64 = 20;
            const scale: f64 = switch (norm) {
                .backward => if (dir == .forward) 1 else 1 / n,
                .forward => if (dir == .forward) 1 / n else 1,
                .ortho => 1 / @sqrt(n),
            };
            @memcpy(a.data, x);
            try fft.transformAxes(al, testing.io, a.view(), &axes, dir, norm);
            for (want, a.data) |w, g| {
                try testing.expectApproxEqAbs(w.re * scale, g.re, 1e-12);
                try testing.expectApproxEqAbs(w.im * scale, g.im, 1e-12);
            }
        }
    }
    // no axes: no change
    @memcpy(a.data, x);
    try fft.transformAxes(al, testing.io, a.view(), &.{}, .forward, .backward);
    try expectBits(f64, floats(f64, x), floats(f64, a.data));
}

test "transformAxes: a permuted, reversed view has a contiguous copy's bits; any worker count" {
    const al = testing.allocator;
    const dims = [_]usize{ 6, 7, 2 };
    var a = try array.Array(Complex(f32)).init(al, &dims);
    defer a.deinit(al);
    signal(f32, floats(f32, a.data), 2);
    // the view: axes 1, 0, 2 of `a`, the old axis 1 reversed
    const v = try (try a.view().slice(&.{ .all, .{ .range = .{ .start = 0, .end = 7, .step = -1 } }, .all })).permute(&.{ 1, 0, 2 });
    var c = try array.copy(al, v);
    defer c.deinit(al);
    const axes = [_]u8{ 0, 1, 2 };
    try fft.transformAxes(al, testing.io, v, &axes, .forward, .ortho);
    try fft.transformAxes(al, Io.failing, c.view(), &axes, .forward, .ortho);
    var back = try array.copy(al, v);
    defer back.deinit(al);
    try expectBits(f32, floats(f32, c.data), floats(f32, back.data));
}

test "realForwardAxes: RealPlan along one axis, then the complex DFT along the others" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const al = testing.allocator;
    const dims = [_]usize{ 5, 8, 3 };
    var x = try array.Array(f64).init(al, &dims);
    defer x.deinit(al);
    signal(f64, x.data, 3);
    // the real axis is the last named: 1
    const axes = [_]u8{ 2, 1 };
    const half = [_]usize{ 5, 5, 3 };
    var got = try array.Array(Complex(f64)).init(al, &half);
    defer got.deinit(al);
    try fft.realForwardAxes(al, testing.io, got.view(), x.view(), &axes, .backward);
    // the complex transform of the reals, cut to the half
    var full = try array.Array(Complex(f64)).init(al, &dims);
    defer full.deinit(al);
    for (full.data, x.data) |*f, r| f.* = .init(r, 0);
    try fft.transformAxes(al, testing.io, full.view(), &axes, .forward, .backward);
    for (0..3) |k| for (0..5) |j| for (0..5) |i| {
        const w = full.view().at(&.{ i, j, k });
        const g = got.view().at(&.{ i, j, k });
        try testing.expectApproxEqAbs(w.re, g.re, 1e-12);
        try testing.expectApproxEqAbs(w.im, g.im, 1e-12);
    };

    // one axis, ortho: RealPlan's bits for each line
    var one = try array.Array(Complex(f64)).init(al, &half);
    defer one.deinit(al);
    try fft.realForwardAxes(al, testing.io, one.view(), x.view(), &.{1}, .ortho);
    var plan = try fft.RealPlan(f64).init(al, 8);
    defer plan.deinit(al);
    const scratch = try al.alloc(f64, plan.scratchLen());
    defer al.free(scratch);
    var line: [8]f64 = undefined;
    var spec: [5]Complex(f64) = undefined;
    for (0..3) |k| for (0..5) |i| {
        for (&line, 0..) |*l, j| l.* = x.view().at(&.{ i, j, k });
        try plan.forward(testing.io, &spec, &line, scratch, .{}, .ortho);
        for (spec, 0..) |s, j| {
            const g = one.view().at(&.{ i, j, k });
            try expectBits(f64, &.{ s.re, s.im }, &.{ g.re, g.im });
        }
    };
}

test "transformAxes and realForwardAxes: bad axes and shapes" {
    const al = testing.allocator;
    var a = try array.Array(Complex(f64)).init(al, &.{ 4, 2 });
    defer a.deinit(al);
    @memset(a.data, .init(0, 0));
    try testing.expectError(error.AxisOutOfRange, fft.transformAxes(al, testing.io, a.view(), &.{2}, .forward, .backward));
    try testing.expectError(error.RepeatedAxis, fft.transformAxes(al, testing.io, a.view(), &.{ 0, 0 }, .forward, .backward));
    var x = try array.Array(f64).init(al, &.{ 6, 2 });
    defer x.deinit(al);
    @memset(x.data, 0);
    try testing.expectError(error.NoAxes, fft.realForwardAxes(al, testing.io, a.view(), x.view(), &.{}, .backward));
    // along axis 1, `out` would need 6 rows
    try testing.expectError(error.DimensionMismatch, fft.realForwardAxes(al, testing.io, a.view(), x.view(), &.{1}, .backward));
    var b = try array.Array(Complex(f64)).init(al, &.{4});
    defer b.deinit(al);
    try testing.expectError(error.RankMismatch, fft.realForwardAxes(al, testing.io, b.view(), x.view(), &.{0}, .backward));
    // 6 reals along axis 0 make 4 values
    try fft.realForwardAxes(al, testing.io, a.view(), x.view(), &.{ 1, 0 }, .backward);
    for (a.data) |c| try testing.expectEqual(@as(f64, 0), c.re);
}

test "transformAxes: SIMD lanes keep each line's bits" {
    // at double precision on x87: its default rounds per code path (issue #264)
    const fp = bitwise.doublePrecision();
    defer if (fp) |p| p.apply();
    const al = testing.allocator;
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    inline for (.{ f32, f64 }) |T| {
        const dims = [_]usize{ 20, 18 };
        var a = try array.Array(Complex(T)).init(al, &dims);
        defer a.deinit(al);
        signal(T, floats(T, a.data), 9);
        const want = try al.dupe(Complex(T), a.data);
        defer al.free(want);
        try fft.transformAxes(al, testing.io, a.view(), &.{ 1, 0 }, .forward, .backward);
        // one line at a time: axis 1's lines, then axis 0's
        var p1 = try fft.Plan(T).init(al, 18);
        defer p1.deinit(al);
        var p0 = try fft.Plan(T).init(al, 20);
        defer p0.deinit(al);
        const scratch = try al.alloc(Complex(T), @max(p0.scratchLen(), p1.scratchLen()));
        defer al.free(scratch);
        try p1.transform(testing.io, want, scratch[0..p1.scratchLen()], .forward, .{ .count = 20, .stride = 20, .distance = 1 }, .backward);
        try p0.transform(testing.io, want, scratch[0..p0.scratchLen()], .forward, .{ .count = 18, .stride = 1, .distance = 20 }, .backward);
        try expectBits(T, floats(T, want), floats(T, a.data));
    }
}
