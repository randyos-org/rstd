//! `uniform` and `normal`: the plain stream for one chunk, the chunks'
//! streams at any worker count, strides, and the samples' statistics.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const threading = @import("../../blas/threading/__root__.zig");
const check = @import("../../blas/_test/check.zig");
const test_io = @import("../../blas/_test/io.zig");
const random = @import("../random.zig");
const stats = rstd.math.kernels.stats;

const testing = std.testing;
const Strided = strided.Strided;
const Xoshiro256 = std.Random.Xoshiro256;
const RandomStream = stats.RandomStream;

/// `n` uniform samples on `[-1, 3)` rebuilt serially: chunk `i` from the
/// seed's stream jumped `i` times.
fn rebuild(comptime T: type, seed: u64, out: []T) void {
    const chunks = random.chunksOf(out.len);
    var s: Xoshiro256 = .init(seed);
    for (0..chunks.count) |c| {
        const ch = chunks.get(c);
        var t = s;
        const r = t.random();
        for (out[ch.start..ch.end]) |*v| v.* = -1 + 4 * r.float(T);
        s.jump();
    }
}

fn bits(comptime T: type, v: T) u64 {
    return if (T == f32) @as(u32, @bitCast(v)) else @bitCast(v);
}

test "uniform: one chunk is the plain stream; the stream moves a jump per chunk" {
    inline for (.{ f32, f64 }) |T| {
        var y: [100]T = undefined;
        var rng: RandomStream = .init(42);
        try stats.uniform(check.io, T, &rng, -1, 3, .of(&y));
        var plain: Xoshiro256 = .init(42);
        const r = plain.random();
        for (y) |v| try testing.expectEqual(bits(T, -1 + 4 * r.float(T)), bits(T, v));
        var moved: RandomStream = .init(42);
        moved.jump(1);
        try testing.expectEqual(moved.state.s, rng.state.s);
        // the next call draws from the moved stream
        var z: [100]T = undefined;
        try stats.uniform(check.io, T, &rng, -1, 3, .of(&z));
        try testing.expect(!std.mem.eql(T, &y, &z));
    }
}

test "uniform, normal: the chunks' streams at any worker count" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    const al = testing.allocator;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    inline for (.{ f32, f64 }) |T| {
        for ([_]usize{ random.chunk_min + 1, 5 * random.chunk_min + 7, 70 * random.chunk_min }) |n| {
            const want = try al.alloc(T, n);
            defer al.free(want);
            rebuild(T, 7, want);
            const got = try al.alloc(T, n);
            defer al.free(got);
            var first: ?[]T = null;
            defer if (first) |f| al.free(f);
            for (0..test_io.worker_runs.len) |c| {
                var rng: RandomStream = .init(7);
                try stats.uniform(runs.io(c), T, &rng, -1, 3, .of(got));
                for (want, got) |w, g| try testing.expectEqual(bits(T, w), bits(T, g));
                var moved: RandomStream = .init(7);
                moved.jump(random.chunksOf(n).count);
                try testing.expectEqual(moved.state.s, rng.state.s);
                var nrng: RandomStream = .init(9);
                try stats.normal(runs.io(c), T, &nrng, 0, 1, .of(got));
                if (first) |f| {
                    for (f, got) |a, b| try testing.expectEqual(bits(T, a), bits(T, b));
                } else first = try al.dupe(T, got);
            }
        }
    }
}

test "uniform, normal: strided writes, element 0 last in memory for a negative stride" {
    var buf: [31]f64 = @splat(-7);
    var rng: RandomStream = .init(3);
    try stats.uniform(check.io, f64, &rng, 0, 1, try Strided(f64).init(&buf, 11, -3));
    var plain: Xoshiro256 = .init(3);
    const r = plain.random();
    for (0..11) |i| try testing.expectEqual(r.float(f64), buf[30 - 3 * i]);
    for (buf, 0..) |v, i| if (i % 3 != 0) try testing.expectEqual(-7, v);
    var nrng: RandomStream = .init(3);
    try stats.normal(check.io, f64, &nrng, 10, 2, try Strided(f64).init(buf[1..], 10, 3));
    var nplain: Xoshiro256 = .init(3);
    const nr = nplain.random();
    for (0..10) |i| try testing.expectEqual(10 + 2 * nr.floatNorm(f64), buf[1 + 3 * i]);
}

test "uniform, normal: range, mean and deviation within five standard errors" {
    const al = testing.allocator;
    const n = 200_000;
    inline for (.{ f32, f64 }) |T| {
        const y = try al.alloc(T, n);
        defer al.free(y);
        var rng: RandomStream = .init(2026);
        try stats.uniform(check.io, T, &rng, 2, 5, .of(y));
        var sum: f64 = 0;
        for (y) |v| {
            try testing.expect(v >= 2 and v <= 5);
            sum += v;
        }
        // uniform on [2, 5): mean 3.5, deviation 3 / √12
        const se_u = 3.0 / @sqrt(12.0) / @sqrt(@as(f64, n));
        try testing.expect(@abs(sum / n - 3.5) < 5 * se_u);
        try stats.normal(check.io, T, &rng, -1, 0.5, .of(y));
        sum = 0;
        var sq: f64 = 0;
        for (y) |v| {
            sum += v;
            sq += (@as(f64, v) + 1) * (@as(f64, v) + 1);
        }
        const se = 0.5 / @sqrt(@as(f64, n));
        try testing.expect(@abs(sum / n + 1) < 5 * se);
        // the variance's standard error: σ² √(2 / n)
        try testing.expect(@abs(sq / n - 0.25) < 5 * 0.25 * @sqrt(2.0 / @as(f64, n)));
    }
}
