//! Compensated summation (Neumaier's, "Rundungsfehleranalyse einiger
//! Verfahren zur Summation endlicher Summen", ZAMM 54, 1974) for `sum`,
//! `asum` and `dot` (T138), through `reduced.zig`'s chunked loops, so the
//! bits depend on neither the worker count nor the order.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../util.zig");
const reduced = @import("reduced.zig");

const Io = std.Io;
const Float = types.Float;

/// A running sum and its compensation, in `W` (`f64` for `f32`).
pub fn Acc(comptime W: type) type {
    return struct {
        s: W = 0,
        c: W = 0,

        const Self = @This();

        // the error-free sum needs `x` and `t` rounded to `W`, which the
        // x87 holds wider until stored (issue #476)
        pub inline fn add(a: *Self, x_wide: W) void {
            const x = util.rounded(W, x_wide);
            const t = util.rounded(W, a.s + x);
            if (@abs(a.s) >= @abs(x)) a.c += (a.s - t) + x else a.c += (x - t) + a.s;
            a.s = t;
        }

        pub fn merge(a: Self, b: Self) Self {
            var r = a;
            r.add(b.s);
            r.c += b.c;
            return r;
        }

        pub fn value(a: Self) W {
            return a.s + a.c;
        }
    };
}

pub const Wide = reduced.Wide;

/// `sum`, compensated: the sum of `x`, of `re + im` for complex.
pub fn sum(io: Io, comptime T: type, n: usize, x: [*]const T, incx: isize) Io.Cancelable!Float(T) {
    return reduced.sum(io, Acc, T, n, x, incx);
}

/// `asum`, compensated: the sum of `|x|`, of `|re| + |im|` for complex.
pub fn asum(io: Io, comptime T: type, n: usize, x: [*]const T, incx: isize) Io.Cancelable!Float(T) {
    return reduced.asum(io, Acc, T, n, x, incx);
}

/// `dot` (`conj` for `dotc`), compensated, each product rounded once.
pub fn dot(io: Io, comptime T: type, comptime conj: bool, n: usize, x: [*]const T, incx: isize, y: [*]const T, incy: isize) Io.Cancelable!T {
    return reduced.dot(io, Acc, T, conj, n, x, incx, y, incy);
}

// ---- tests ----

const testing = std.testing;
const api = @import("api.zig");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../_test/check.zig");
const test_io = @import("../_test/io.zig");
const threading = @import("../threading/__root__.zig");

test "compensated: the sums plain summation loses" {
    const io = check.io;
    const x = [_]f64{ 1e16, 1, -1e16, 1 };
    const ones = [_]f64{ 1, 1, 1, 1 };
    const v: strided.ConstStrided(f64) = .of(&x);
    try testing.expectEqual(@as(f64, 2), try api.sumWith(io, f64, v, .compensated));
    try testing.expectEqual(@as(f64, 2), try api.dotWith(io, f64, v, .of(&ones), .compensated));
    try testing.expectEqual(try api.sum(io, f64, v), try api.sumWith(io, f64, v, .plain));
    const neg = [_]f64{ -1e16, 1, 1e16, 1 };
    try testing.expectEqual(@as(f64, 2e16 + 2), try api.asumWith(io, f64, .of(&neg), .compensated));
    // a negative stride reads the view backward
    const back: strided.ConstStrided(f64) = try .init(&x, 4, -1);
    try testing.expectEqual(@as(f64, 2), try api.dotWith(io, f64, back, try .init(&ones, 4, -1), .compensated));
    // complex: (1 + 2i)(3 - i) + ..., and conj(x) . y
    const C = types.Complex64;
    const cx = [_]C{ .init(1, 2), .init(1e16, 0), .init(-1e16, 0) };
    const cy = [_]C{ .init(3, -1), .init(1, 0), .init(1, 0) };
    const d = try api.dotWith(io, C, .of(&cx), .of(&cy), .compensated);
    try testing.expectEqual(@as(f64, 5), d.re);
    try testing.expectEqual(@as(f64, 5), d.im);
    const dc = try api.dotcWith(io, C, .of(&cx), .of(&cy), .compensated);
    try testing.expectEqual(@as(f64, 1), dc.re);
    try testing.expectEqual(@as(f64, -7), dc.im);
    // f32 sums in f64, rounded once
    const xf = [_]f32{ 1e8, 1, -1e8, 1 };
    try testing.expectEqual(@as(f32, 2), try api.sumWith(io, f32, .of(&xf), .compensated));
}

test "compensated: one worker's bits at any worker count" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    const al = testing.allocator;
    const saved = threading.test_serial_max;
    threading.test_serial_max = 1;
    defer threading.test_serial_max = saved;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = 1 << 16;
    const x = try al.alloc(f64, n);
    defer al.free(x);
    check.fill(f64, x, 3);
    var got: [test_io.worker_runs.len]f64 = undefined;
    for (&got, 0..) |*g, c| g.* = try api.sumWith(runs.io(c), f64, .of(x), .compensated);
    for (got[1..]) |g| try testing.expectEqual(@as(u64, @bitCast(got[0])), @as(u64, @bitCast(g)));
}
