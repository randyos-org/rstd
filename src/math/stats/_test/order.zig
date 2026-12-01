//! The median and quantiles by selection (#1163) against a sort: the
//! median's bits against the sorted middle, and every method's quantiles
//! the same for any order of the input.

const std = @import("std");
const check = @import("../../kernels/blas/_test/check.zig");
const sort = @import("../../../sort.zig");
const mad = @import("../../kernels/stats/mad.zig");
const stats = @import("../__root__.zig");

const testing = std.testing;
const Complex = std.math.Complex;

/// The median of `xs` from a sorted copy, as `median` took it before #1163.
fn sortedMedian(comptime T: type, xs: []const T) !T {
    const s = try testing.allocator.dupe(T, xs);
    defer testing.allocator.free(s);
    sort.sort(T, s, .ascend);
    const n = s.len;
    if (n % 2 == 1) return s[n / 2];
    const lo = s[n / 2 - 1];
    const hi = s[n / 2];
    if (comptime @typeInfo(T) == .float) return mad.midpoint(T, lo, hi) else return .{ .re = mad.midpoint(@TypeOf(lo.re), lo.re, hi.re), .im = mad.midpoint(@TypeOf(lo.im), lo.im, hi.im) };
}

fn expectBits(comptime T: type, want: T, got: T) !void {
    try testing.expectEqualSlices(u8, std.mem.asBytes(&want), std.mem.asBytes(&got));
}

test "median: the sorted middle's bits, every size, ties, f32, f64 and complex" {
    const al = testing.allocator;
    inline for (.{ f32, f64, Complex(f64) }) |T| {
        var x: [130]T = undefined;
        for (0..3) |seed| {
            if (comptime @typeInfo(T) != .float) {
                check.fill(T, &x, seed);
            } else if (seed < 2) check.fill(T, &x, seed) else check.fillSeq(T, &x, seed);
            for (1..x.len + 1) |n| try expectBits(T, try sortedMedian(T, x[0..n]), try stats.median(al, T, x[0..n]));
        }
    }
}

test "quantiles: every method the same for any order of the input" {
    const al = testing.allocator;
    const p = [_]f64{ 0, 0.01, 0.1, 0.25, 1.0 / 3.0, 0.5, 0.5, 0.75, 0.9, 0.999, 1 };
    var prng: std.Random.DefaultPrng = .init(3);
    for ([_]usize{ 1, 2, 3, 7, 40, 401 }) |n| {
        const x = try al.alloc(f64, n);
        defer al.free(x);
        for (0..2) |seed| {
            if (seed == 0) check.fill(f64, x, n) else check.fillSeq(f64, x, n);
            const sorted = try al.dupe(f64, x);
            defer al.free(sorted);
            sort.sort(f64, sorted, .ascend);
            prng.random().shuffle(f64, x);
            for (std.enums.values(stats.QuantileMethod)) |m| {
                var want: [p.len]f64 = undefined;
                var got: [p.len]f64 = undefined;
                try stats.quantileIntoWith(al, f64, &want, sorted, &p, .{ .method = m });
                try stats.quantileIntoWith(al, f64, &got, x, &p, .{ .method = m });
                try testing.expectEqualSlices(u8, std.mem.asBytes(&want), std.mem.asBytes(&got));
                // one at a time: the same as in a set
                for (p, got) |q, g| {
                    var one: [1]f64 = undefined;
                    try stats.quantileIntoWith(al, f64, &one, x, &.{q}, .{ .method = m });
                    try expectBits(f64, g, one[0]);
                }
            }
        }
    }
}

test "median and quantiles: the last NaN when NaNs count" {
    const al = testing.allocator;
    const a: f64 = @bitCast(@as(u64, 0x7ff8000000000001));
    const b: f64 = @bitCast(@as(u64, 0x7ff8000000000002));
    const x = [_]f64{ 1, a, 3, b, 2 };
    try expectBits(f64, b, try stats.median(al, f64, &x));
    var out: [2]f64 = undefined;
    try stats.quantileInto(al, f64, &out, &x, &.{ 0.2, 0.9 });
    try expectBits(f64, b, out[0]);
    try expectBits(f64, b, out[1]);
}
