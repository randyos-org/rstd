//! `absDeviationSum` against a direct sum in `f128`, in every `Summation`
//! mode, its NaN and infinities, and its bits at any worker count.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const strided = rstd.math.kernels.blas.strided;
const threading = @import("../../blas/threading/__root__.zig");
const fast = @import("../../blas/blas1/fast.zig");
const check = @import("../../blas/_test/check.zig");
const test_io = @import("../../blas/_test/io.zig");
const api = @import("../../blas/blas1/api.zig");
const stats = rstd.math.kernels.stats;

const testing = std.testing;
const Float = types.Float;
const isComplex = types.isComplex;
const ConstStrided = strided.ConstStrided;
const Complex32 = types.Complex32;
const Complex64 = types.Complex64;
const Summation = api.Summation;

/// `Σ|x − m|` in `f128`.
fn want(comptime T: type, m: T, x: ConstStrided(T)) f128 {
    var r: f128 = 0;
    for (0..x.n) |i| {
        const a = x.get(i);
        if (comptime isComplex(T)) {
            const dr = @as(f128, a.re) - @as(f128, m.re);
            const di = @as(f128, a.im) - @as(f128, m.im);
            r += @sqrt(dr * dr + di * di);
        } else r += @abs(@as(f128, a) - @as(f128, m));
    }
    return r;
}

/// The error bound per mode, relative to the sum (every term is positive):
/// `deviation.zig`'s tests' bound, plus `hypot`'s rounding.
fn bound(comptime T: type, s: Summation, n: usize, sum: f128) f128 {
    const F = Float(T);
    const e: f128 = std.math.floatEps(F);
    const wide: f128 = if (F == f32) std.math.floatEps(f64) else e;
    const k: f128 = @floatFromInt(n + 4);
    const lanes = comptime fast.serves(T) and !isComplex(T);
    return sum * switch (s) {
        .plain => 2 * e + k * wide,
        .compensated, .reproducible => 4 * e + 2 * wide,
        .fast => if (lanes) @as(f128, @floatFromInt(n / 4 + 2 * fast.W + 10)) * e else 2 * e + k * wide,
    };
}

const all_types = .{ f32, f64, Complex32, Complex64 };
const modes = [_]Summation{ .plain, .compensated, .fast, .reproducible };

test "absDeviationSum: within each mode's bound of an f128 sum" {
    const al = testing.allocator;
    const n_max = 9000;
    const sizes = [_]usize{ 0, 1, 2, 7, 63, 64, 65, 1000, 4097, n_max };
    const strides = [_]isize{ 1, 2, -3 };
    inline for (all_types) |T| {
        const buf = try al.alloc(T, 3 * n_max);
        defer al.free(buf);
        check.fill(T, buf, 11);
        const m = check.val(T, 0.125, -0.25);
        for (sizes) |n| for (strides) |st| {
            const x = try ConstStrided(T).init(buf[0..if (n == 0) 0 else (n - 1) * @abs(st) + 1], n, st);
            const w = want(T, m, x);
            for (modes) |s| {
                const r = try stats.absDeviationSum(check.io, T, s, .include, m, x);
                try testing.expectEqual(n, r.count);
                if (!(@abs(r.sum - w) <= bound(T, s, n, w))) {
                    std.debug.print("absDeviationSum {s} {t} n={d} stride={d}: {d}, want {d}\n", .{ @typeName(T), s, n, st, r.sum, @as(f64, @floatCast(w)) });
                    return error.TestUnexpectedResult;
                }
            }
        };
    }
}

test "absDeviationSum: NaN and infinities; omitting NaNs sums the rest" {
    inline for (all_types) |T| {
        for (modes) |s| {
            var x: [100]T = undefined;
            check.fill(T, &x, 3);
            const nan = std.math.nan(f64);
            x[57] = check.val(T, nan, 0);
            try testing.expect(std.math.isNan((try stats.absDeviationSum(check.io, T, s, .include, check.val(T, 0, 0), .of(&x))).sum));
            var rest: [100]T = undefined;
            var k: usize = 0;
            for (x, 0..) |a, i| if (i != 57) {
                rest[k] = a;
                k += 1;
            };
            const m = check.val(T, 0.5, 0.25);
            const got = try stats.absDeviationSum(check.io, T, s, .omit, m, .of(&x));
            const ref = try stats.absDeviationSum(check.io, T, if (s == .fast) .plain else s, .include, m, .of(rest[0..k]));
            try testing.expectEqual(k, got.count);
            try testing.expectEqual(ref.sum, got.sum);
            x[57] = check.val(T, std.math.inf(f64), 0);
            try testing.expect(!std.math.isFinite((try stats.absDeviationSum(check.io, T, s, .include, m, .of(&x))).sum));
        }
    }
}

test "absDeviationSum: one worker's bits at any worker count" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    const al = testing.allocator;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = (1 << 16) + 37;
    inline for (all_types) |T| {
        const x = try al.alloc(T, 3 * n);
        defer al.free(x);
        check.fillMixed(T, x, 5);
        const m = check.val(T, 0.5, 0.25);
        const views = [_]ConstStrided(T){ .of(x[0..n]), try .init(x, n, -3) };
        for (views) |v| for (modes) |s| for ([_]stats.Nan{ .include, .omit }) |nan| {
            var outs: [test_io.worker_runs.len]f128 = undefined;
            for (&outs, 0..) |*o, c| {
                const io = runs.io(c);
                // the same chunks at every count: only the workers differ
                threading.test_serial_max = 4096;
                o.* = (try stats.absDeviationSum(io, T, s, nan, m, v)).sum;
            }
            for (outs[1..]) |o| try testing.expectEqual(@as(u128, @bitCast(outs[0])), @as(u128, @bitCast(o)));
        };
    }
}
