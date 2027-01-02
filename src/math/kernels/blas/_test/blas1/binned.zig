//! Tests: reproducible (binned) summation (`blas1/binned.zig`, #574): the
//! same bits in any order and grouping, close to the exact sum, and the
//! infinities, NaNs and huge values.

const std = @import("std");
const rstd = @import("rstd");
const binned = @import("../../blas1/binned.zig");
const api = @import("../../blas1/api.zig");
const strided = rstd.math.kernels.blas.strided;
const threading = @import("../../threading/__root__.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../check.zig");
const test_io = @import("../io.zig");

const testing = std.testing;
const Binned = binned.Binned;

/// Values over a wide range of magnitudes and both signs.
fn wide(buf: []f64, seed: u64) void {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    for (buf) |*x| {
        const m = r.float(f64) * 2 - 1;
        x.* = std.math.ldexp(m, r.intRangeAtMost(i32, -60, 60));
    }
}

fn sumOf(xs: []const f64) f64 {
    var a: Binned(f64) = .{};
    for (xs) |x| a.add(x);
    return a.value();
}

test "binned: the same bits in any order and any grouping" {
    var xs: [3000]f64 = undefined;
    wide(&xs, 574);
    const want = sumOf(&xs);
    var prng = std.Random.DefaultPrng.init(1);
    for (0..20) |_| {
        prng.random().shuffle(f64, &xs);
        try testing.expectEqual(@as(u64, @bitCast(want)), @as(u64, @bitCast(sumOf(&xs))));
        // in parts, merged in a scrambled order
        var parts: [7]Binned(f64) = @splat(.{});
        for (xs, 0..) |x, i| parts[(i * 5 + i / 3) % parts.len].add(x);
        var m: Binned(f64) = .{};
        for ([_]usize{ 3, 0, 6, 2, 5, 1, 4 }) |p| m = parts[p].merge(m);
        try testing.expectEqual(@as(u64, @bitCast(want)), @as(u64, @bitCast(m.value())));
    }
}

test "binned: within a few ulps of the exact sum, where plain summation loses it" {
    const hard = [_]f64{ 1e16, 1, -1e16, 1, 1e-20, -1e-20 };
    try testing.expectEqual(@as(f64, 2), sumOf(&hard));
    var xs: [3000]f64 = undefined;
    wide(&xs, 7);
    var exact: f128 = 0;
    for (xs) |x| exact += x;
    const got = sumOf(&xs);
    try testing.expectApproxEqAbs(@as(f64, @floatCast(exact)), got, 4 * std.math.floatEps(f64) * @abs(@as(f64, @floatCast(exact))));
}

test "binned: infinities, NaN, huge and tiny values" {
    const inf = std.math.inf(f64);
    try testing.expectEqual(inf, sumOf(&.{ 1, inf, 2 }));
    try testing.expect(std.math.isNan(sumOf(&.{ inf, 1, -inf })));
    try testing.expect(std.math.isNan(sumOf(&.{ 1, std.math.nan(f64) })));
    const big = std.math.floatMax(f64);
    // the largest magnitude sets the bins: 1 is 2^66 below 1e20, within them
    try testing.expectEqual(@as(f64, 1), sumOf(&.{ 1e20, 1, -1e20 }));
    try testing.expectEqual(@as(f64, 0), sumOf(&.{ big, -big }));
    try testing.expectEqual(big / 2, sumOf(&.{ big / 4, big / 4 }));
    try testing.expectEqual(@as(f64, 3e300), sumOf(&.{ 1e300, 2e300 }));
    try testing.expectEqual(@as(f64, 0), sumOf(&.{}));
    // subnormals sum down to the finest bin's granularity, 2^-1069
    const small = std.math.ldexp(@as(f64, 1), -1060);
    try testing.expectEqual(2 * small, sumOf(&.{ small, small }));
    try testing.expectEqual(@as(f64, 0), sumOf(&.{ std.math.floatTrueMin(f64), std.math.floatTrueMin(f64) }));
    // more deposits than a bin takes between renormalizations
    var ones: [5000]f64 = @splat(1);
    try testing.expectEqual(@as(f64, 5000), sumOf(&ones));
}

test "binned: sumWith, asumWith and dotWith in every type, f32 rounded once from f64" {
    const io = check.io;
    const x = [_]f64{ 1e16, 1, -1e16, 1 };
    const ones = [_]f64{ 1, 1, 1, 1 };
    const v: strided.ConstStrided(f64) = .of(&x);
    try testing.expectEqual(@as(f64, 2), try api.sumWith(io, f64, v, .reproducible));
    try testing.expectEqual(@as(f64, 2), try api.dotWith(io, f64, v, .of(&ones), .reproducible));
    try testing.expectEqual(@as(f64, 2e16 + 2), try api.asumWith(io, f64, .of(&x), .reproducible));
    const back: strided.ConstStrided(f64) = try .init(&x, 4, -1);
    try testing.expectEqual(@as(f64, 2), try api.sumWith(io, f64, back, .reproducible));
    const xf = [_]f32{ 1e8, 1, -1e8, 1 };
    try testing.expectEqual(@as(f32, 2), try api.sumWith(io, f32, .of(&xf), .reproducible));
    const C = types.Complex64;
    const cx = [_]C{ .init(1, 2), .init(1e16, 0), .init(-1e16, 0) };
    const cy = [_]C{ .init(3, -1), .init(1, 0), .init(1, 0) };
    const d = try api.dotWith(io, C, .of(&cx), .of(&cy), .reproducible);
    try testing.expectEqual(@as(f64, 5), d.re);
    try testing.expectEqual(@as(f64, 5), d.im);
    const dc = try api.dotcWith(io, C, .of(&cx), .of(&cy), .reproducible);
    try testing.expectEqual(@as(f64, 1), dc.re);
    try testing.expectEqual(@as(f64, -7), dc.im);
    inline for (.{ f32, f64, types.Complex32, types.Complex64 }) |T| {
        var buf: [257]T = undefined;
        check.fill(T, &buf, 3);
        _ = try api.sumWith(io, T, .of(&buf), .reproducible);
    }
}

test "binned: one worker's bits at any worker count and chunking" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    const al = testing.allocator;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = (1 << 16) + 13;
    const x = try al.alloc(f64, n);
    defer al.free(x);
    wide(x, 3);
    const want = sumOf(x);
    const saved = threading.test_serial_max;
    defer threading.test_serial_max = saved;
    for ([_]u64{ 1, 4096 }) |serial| {
        threading.test_serial_max = serial;
        for (0..test_io.worker_runs.len) |c| {
            const got = try api.sumWith(runs.io(c), f64, .of(x), .reproducible);
            try testing.expectEqual(@as(u64, @bitCast(want)), @as(u64, @bitCast(got)));
        }
    }
}
