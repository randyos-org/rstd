//! `centralMoments` against a direct sum in `f128`, in every `Summation`
//! mode, its NaN and infinities, and its bits at any worker count.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const threading = @import("../../blas/threading/__root__.zig");
const fast = @import("../../blas/blas1/fast.zig");
const check = @import("../../blas/_test/check.zig");
const test_io = @import("../../blas/_test/io.zig");
const api = @import("../../blas/blas1/api.zig");
const stats = rstd.math.kernels.stats;

const testing = std.testing;
const ConstStrided = strided.ConstStrided;
const Summation = api.Summation;

/// `Σd^p` for `p` 1 to 4 in `f128`, and the sums of their magnitudes.
const Want = struct { s: [4]f128 = @splat(0), mag: [4]f128 = @splat(0) };

fn want(comptime T: type, m: T, x: ConstStrided(T)) Want {
    var r: Want = .{};
    for (0..x.n) |i| {
        const d = @as(f128, x.get(i)) - @as(f128, m);
        var t: f128 = 1;
        for (0..4) |p| {
            t *= d;
            r.s[p] += t;
            r.mag[p] += @abs(t);
        }
    }
    return r;
}

/// The error bound of `Σd^p` per mode, in epsilons of the terms'
/// magnitudes: `deviation.zig`'s tests' bound, plus a rounding per
/// product forming the power, in the type it is formed in.
fn bound(comptime T: type, s: Summation, n: usize, p: usize, mag: f128) f128 {
    const e: f128 = std.math.floatEps(T);
    const wide: f128 = if (T == f32) std.math.floatEps(f64) else e;
    const k: f128 = @floatFromInt(n + 2);
    const powers: f128 = @floatFromInt(p + 1);
    return mag * switch (s) {
        .plain => 2 * e + (k + powers) * wide,
        .compensated, .reproducible => 4 * e + powers * wide,
        .fast => if (comptime fast.serves(T)) @as(f128, @floatFromInt(n / 4 + 2 * fast.W + 10)) * e + powers * e else 2 * e + (k + powers) * wide,
    };
}

fn parts(comptime T: type, r: stats.CentralMomentSums(T)) [4]f128 {
    return .{ r.sum, r.m2, r.m3, r.m4 };
}

const all_types = .{ f32, f64 };
const modes = [_]Summation{ .plain, .compensated, .fast, .reproducible };

test "centralMoments: within each mode's bound of an f128 sum" {
    const al = testing.allocator;
    const n_max = 9000;
    const sizes = [_]usize{ 0, 1, 2, 7, 63, 64, 65, 1000, 4097, n_max };
    const strides = [_]isize{ 1, 2, -3 };
    inline for (all_types) |T| {
        const buf = try al.alloc(T, 3 * n_max);
        defer al.free(buf);
        check.fill(T, buf, 11);
        const m: T = 0.125;
        for (sizes) |n| for (strides) |st| {
            const x = try ConstStrided(T).init(buf[0..if (n == 0) 0 else (n - 1) * @abs(st) + 1], n, st);
            const w = want(T, m, x);
            for (modes) |s| {
                const r = try stats.centralMoments(check.io, T, s, .include, m, x);
                try testing.expectEqual(n, r.count);
                const got = parts(T, r);
                for (0..4) |p| {
                    if (!(@abs(got[p] - w.s[p]) <= bound(T, s, n, p, w.mag[p]))) {
                        std.debug.print("centralMoments {s} {t} n={d} stride={d} power {d}: {d}, want {d}\n", .{ @typeName(T), s, n, st, p + 1, @as(f64, @floatCast(got[p])), @as(f64, @floatCast(w.s[p])) });
                        return error.TestUnexpectedResult;
                    }
                }
            }
        };
    }
}

test "centralMoments: a NaN or an infinity makes every sum NaN or infinite" {
    inline for (all_types) |T| {
        for (modes) |s| {
            var x: [100]T = undefined;
            check.fill(T, &x, 3);
            x[57] = std.math.nan(T);
            for (parts(T, try stats.centralMoments(check.io, T, s, .include, 0, .of(&x)))) |v| try testing.expect(std.math.isNan(v));
            x[57] = std.math.inf(T);
            // infinite, or NaN where a compensation meets it
            for (parts(T, try stats.centralMoments(check.io, T, s, .include, 0, .of(&x)))) |v| try testing.expect(!std.math.isFinite(v));
        }
    }
}

test "centralMoments: omitting NaNs sums the rest, `.fast` as `.plain`" {
    inline for (all_types) |T| {
        for (modes) |s| {
            var x: [100]T = undefined;
            check.fill(T, &x, 3);
            x[3] = std.math.nan(T);
            x[57] = std.math.nan(T);
            var rest: [100]T = undefined;
            var k: usize = 0;
            for (x, 0..) |a, i| if (i != 3 and i != 57) {
                rest[k] = a;
                k += 1;
            };
            const got = try stats.centralMoments(check.io, T, s, .omit, 0.5, .of(&x));
            const ref = try stats.centralMoments(check.io, T, if (s == .fast) .plain else s, .include, 0.5, .of(rest[0..k]));
            try testing.expectEqual(k, got.count);
            const g = parts(T, got);
            const r = parts(T, ref);
            for (0..4) |j| try testing.expectEqual(@as(u128, @bitCast(r[j])), @as(u128, @bitCast(g[j])));
        }
    }
}

test "centralMoments: one worker's bits at any worker count" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    const al = testing.allocator;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = (1 << 16) + 37;
    inline for (all_types) |T| {
        const x = try al.alloc(T, 3 * n);
        defer al.free(x);
        check.fillMixed(T, x, 5);
        const views = [_]ConstStrided(T){ .of(x[0..n]), try .init(x, n, -3) };
        for (views) |v| for (modes) |s| for ([_]stats.Nan{ .include, .omit }) |nan| {
            var outs: [test_io.worker_runs.len][4]f128 = undefined;
            for (&outs, 0..) |*o, c| {
                const io = runs.io(c);
                // the same chunks at every count: only the workers differ
                threading.test_serial_max = 4096;
                o.* = parts(T, try stats.centralMoments(io, T, s, nan, 0.5, v));
            }
            for (outs[1..]) |o| for (0..4) |k| {
                try testing.expectEqual(@as(u128, @bitCast(outs[0][k])), @as(u128, @bitCast(o[k])));
            };
        };
    }
}
