//! `Plan`'s four-step split (`../split.zig`) against the plain plans, and its
//! bits through `io` against on one thread.

const std = @import("std");
const fft = @import("../__root__.zig");
const split = @import("../split.zig");

const testing = std.testing;
const Complex = std.math.Complex;
const Plan = fft.Plan;

fn signal(comptime T: type, out: []Complex(T)) void {
    var rng = std.Random.DefaultPrng.init(out.len);
    for (out) |*x| x.* = .init(@floatCast(rng.random().float(f64) * 2 - 1), @floatCast(rng.random().float(f64) * 2 - 1));
}

/// The split of `n` by `n1` against `initOwn`'s plan, both directions; its batch
/// through `io` against `exec` on this thread, bit for bit.
fn check(comptime T: type, n: usize, n1: usize, tolerance: f64) !void {
    const al = testing.allocator;
    var s = try Plan(T).initSplit(al, n, n1);
    defer s.deinit(al);
    var p = try Plan(T).initOwn(al, n);
    defer p.deinit(al);
    const scratch = try al.alloc(Complex(T), @max(s.scratchLen(), p.scratchLen()));
    defer al.free(scratch);
    const x = try al.alloc(Complex(T), 3 * n);
    defer al.free(x);
    const want = x[0..n];
    const got = x[n .. 2 * n];
    const seq = x[2 * n ..];
    signal(T, want);
    @memcpy(got, want);
    @memcpy(seq, want);
    for ([_]fft.Direction{ .forward, .backward }) |dir| {
        try p.transform(testing.io, want, scratch[0..p.scratchLen()], dir, .{}, .ortho);
        try s.transform(testing.io, got, scratch[0..s.scratchLen()], dir, .{}, .ortho);
        const fwd = dir == .forward;
        s.exec(seq, scratch[n..s.scratchLen()], 1 / @sqrt(@as(T, @floatFromInt(n))), fwd);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(got), std.mem.sliceAsBytes(seq));
        var err: f64 = 0;
        for (want, got) |a, b| err = @max(err, @abs(@as(f64, a.re) - b.re), @abs(@as(f64, a.im) - b.im));
        try testing.expect(err < tolerance);
    }
}

test "the split: past 11, n1 the largest divisor up to √n, from min_n" {
    try testing.expectEqual(@as(?usize, null), split.factor(32 * 1009));
    try testing.expectEqual(@as(?usize, 64), split.factor(64 * 1009));
    try testing.expectEqual(@as(?usize, 208), split.factor(13 * 13 * 256));
    // 2, 3, 5 and 7 alone: the plain plans
    try testing.expectEqual(@as(?usize, null), split.factor(1 << 20));
    try testing.expectEqual(@as(?usize, null), split.factor(70000));
    // 2 65537: no factor from 32 to √n
    try testing.expectEqual(@as(?usize, null), split.factor(2 * 65537));
}

test "the split matches the plain plans, and its threads keep the bits" {
    // rstd's own, not vDSP's
    _ = fft.useAccelerate(false);
    defer _ = fft.useAccelerate(true);
    // pffft's columns and Bluestein's rows; the generic pass in lanes; pffft's both
    inline for (.{ .{ f64, 1e-13 }, .{ f32, 1e-5 } }) |c| {
        try check(c[0], 64 * 1009, 64, c[1]);
        try check(c[0], 13 * 13 * 256, 208, c[1]);
        try check(c[0], 1 << 16, 256, c[1]);
    }
    var p = try Plan(f64).init(testing.allocator, 64 * 1009);
    defer p.deinit(testing.allocator);
    try testing.expect(p.kind == .split);
}
