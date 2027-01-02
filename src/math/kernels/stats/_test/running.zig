//! `RunningMoments.merge`: two runs merged against one run over all, the
//! two-pass variance, and empty sides.

const std = @import("std");
const rstd = @import("rstd");
const check = @import("../../blas/_test/check.zig");
const stats = rstd.math.kernels.stats;

const testing = std.testing;
const RunningMoments = stats.RunningMoments;

/// The two-pass mean and population `m2` in `f128`.
fn twoPass(comptime F: type, x: []const F) [2]f128 {
    var s: f128 = 0;
    for (x) |v| s += v;
    const m = s / @as(f128, @floatFromInt(x.len));
    var m2: f128 = 0;
    for (x) |v| m2 += (v - m) * (v - m);
    return .{ m, m2 };
}

test "RunningMoments.merge: two runs as one, near the two-pass sums" {
    inline for (.{ f32, f64 }) |F| {
        var x: [1000]F = undefined;
        check.fill(F, &x, 4);
        // shifted, so the means differ and matter
        for (x[600..]) |*v| v.* += 3;
        for ([_]usize{ 1, 17, 500, 600, 999 }) |cut| {
            var a: RunningMoments(F) = .{};
            var b: RunningMoments(F) = .{};
            var all: RunningMoments(F) = .{};
            for (x[0..cut]) |v| a.push(v);
            for (x[cut..]) |v| b.push(v);
            for (x) |v| all.push(v);
            a.merge(b);
            try testing.expectEqual(all.count, a.count);
            const w = twoPass(F, &x);
            const tol: f128 = if (F == f32) 1e-5 else 1e-13;
            try testing.expect(@abs(a.avg - w[0]) <= tol * (1 + @abs(w[0])));
            try testing.expect(@abs(a.m2 - w[1]) <= tol * w[1]);
            try testing.expect(@abs(a.m2 - all.m2) <= tol * w[1]);
            try testing.expectApproxEqRel(try all.variance(.sample), try a.variance(.sample), if (F == f32) 1e-5 else 1e-13);
        }
    }
}

test "RunningMoments.merge: an empty side leaves the other" {
    var a: RunningMoments(f64) = .{};
    var b: RunningMoments(f64) = .{};
    for ([_]f64{ 2, 4, 4, 4, 5, 5, 7, 9 }) |v| b.push(v);
    const before = b;
    b.merge(a);
    try testing.expectEqual(before, b);
    a.merge(b);
    try testing.expectEqual(b, a);
    var e: RunningMoments(f64) = .{};
    e.merge(.{});
    try testing.expectError(error.EmptyInput, e.mean());
    // one and one: the mean and m2 of the pair
    var p: RunningMoments(f64) = .{};
    var q: RunningMoments(f64) = .{};
    p.push(1);
    q.push(3);
    p.merge(q);
    try testing.expectEqual(2, try p.mean());
    try testing.expectEqual(2, try p.variance(.sample));
}
