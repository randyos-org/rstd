//! What the `.low` forms' tests share: the gap to an `f128` reference in
//! ulps over sweeps of each range, exact special cases, and an element's
//! bits wherever it falls.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../../blas/_test/check.zig");
const test_io = @import("../../../blas/_test/io.zig");
const threading = @import("../../../blas/threading/__root__.zig");
const low = @import("../util.zig");

const testing = std.testing;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

/// `got`'s gap to `want` in ulps of `T` at `want`, subnormal ulps below
/// `T`'s normal range; an infinite `got` counts as `2^(max exponent + 1)`,
/// as if the exponent range went on, and as exact where `want` is past it.
/// Infinite if one is NaN and not both.
pub fn ulps(comptime T: type, got: T, want: f128) f128 {
    const inf = std.math.inf(f128);
    if (std.math.isNan(want) or std.math.isNan(got)) return if (std.math.isNan(want) and std.math.isNan(got)) 0 else inf;
    if (std.math.isInf(want)) return if (got == want) 0 else inf;
    const top = std.math.ldexp(@as(f128, 1), std.math.floatExponentMax(T) + 1);
    if (std.math.isInf(got) and @abs(want) >= top and (got > 0) == (want > 0)) return 0;
    const g: f128 = if (std.math.isInf(got)) std.math.copysign(top, got) else got;
    const e = if (want == 0) std.math.floatExponentMin(T) else std.math.frexp(want).exponent - 1;
    const exp = std.math.clamp(e, std.math.floatExponentMin(T), std.math.floatExponentMax(T));
    return @abs(g - want) / std.math.ldexp(@as(f128, 1), exp - std.math.floatMantissaBits(T));
}

/// `n` points from `lo` to `hi`, both of one sign, evenly spaced in their
/// bits, into `buf`.
pub fn sweep(comptime T: type, buf: []T, lo: T, hi: T) void {
    const B = @Int(.unsigned, @bitSizeOf(T));
    const a: u128 = @as(B, @bitCast(lo));
    const b: u128 = @as(B, @bitCast(hi));
    const n = buf.len;
    for (buf, 0..) |*v, i| {
        const t = if (a <= b) a + (b - a) * i / (n - 1) else a - (a - b) * i / (n - 1);
        v.* = @bitCast(@as(B, @intCast(t)));
    }
}

/// `with(x)` (a `*With` form at `.low`) within `bound` ulps of `ref(x)` in
/// `f128` over a sweep of `[lo, hi]` and `[-hi, -lo]`; the worst printed if
/// not. Skipped where `.low` is the plain function (`expectHighIsPlain`).
pub fn expectWithin(comptime T: type, comptime with: anytype, comptime ref: fn (f128) f128, lo: T, hi: T, bound: f128) !void {
    if (comptime !low.available(T)) return;
    const al = testing.allocator;
    const n = 20000;
    const x = try al.alloc(T, n);
    defer al.free(x);
    const y = try al.alloc(T, n);
    defer al.free(y);
    var worst: f128 = 0;
    var at: usize = 0;
    for ([_]T{ 1, -1 }) |sign| {
        sweep(T, x, sign * lo, sign * hi);
        try with(check.io, T, .of(x), .of(y), .low);
        for (x, y, 0..) |a, g, i| {
            const u = ulps(T, g, ref(a));
            if (u > worst) {
                worst = u;
                at = i;
            }
        }
        if (worst > bound) {
            std.debug.print("{s} {e}: got {e}, want {e}, {d:.3} ulp\n", .{ @typeName(T), x[at], y[at], @as(f64, @floatCast(ref(x[at]))), @as(f64, @floatCast(worst)) });
            return error.TestUnexpectedResult;
        }
    }
}

/// `with(x)` at `.low` is `want` bit for bit at each of `x`, a NaN any NaN.
pub fn expectExact(comptime T: type, comptime with: anytype, x: []const T, want: []const T) !void {
    var y: [64]T = undefined;
    try with(check.io, T, .of(x), .of(y[0..x.len]), .low);
    for (want, y[0..x.len]) |w, g| {
        if (std.math.isNan(w)) try testing.expect(std.math.isNan(g)) else try testing.expectEqual(bits(T, w), bits(T, g));
    }
}

pub fn bits(comptime T: type, v: T) @Int(.unsigned, @bitSizeOf(T)) {
    return @bitCast(v);
}

pub const sizes = [_]usize{ 0, 1, 3, 15, 16, 17, 64, 1000, 3001 };
const strides = [_][2]isize{ .{ 1, 1 }, .{ 2, 1 }, .{ 1, -3 }, .{ -2, -1 } };

pub fn span(n: usize, stride: isize) usize {
    return if (n == 0) 0 else (n - 1) * @abs(stride) + 1;
}

/// `check.fill`'s `[-1, 1]` times `scale`, with a NaN, infinities, a
/// subnormal and `-0` among the values.
pub fn fillSpecial(comptime T: type, buf: []T, seed: u64, scale: T) void {
    check.fill(T, buf, seed);
    for (buf, 0..) |*v, i| v.* = switch (i % 29) {
        5 => std.math.nan(T),
        11 => std.math.inf(T),
        17 => -std.math.inf(T),
        23 => std.math.floatTrueMin(T),
        26 => -0.0,
        else => v.* * scale,
    };
}

/// `with` at `.low` gives each element `one(x)`'s bits in `@Vector` blocks,
/// tails and strided views, with NaNs, infinities, a subnormal and `-0`
/// among its neighbors, and the same bytes at any worker count. `scale`
/// spreads `check.fill`'s `[-1, 1]` over the special ranges.
pub fn expectSameBits(comptime T: type, comptime with: anytype, comptime one: fn (T) T, scale: T) !void {
    const al = testing.allocator;
    const bx = try al.alloc(T, 3 * 3001);
    defer al.free(bx);
    const by = try al.alloc(T, 3 * 3001);
    defer al.free(by);
    fillSpecial(T, bx, 11, scale);
    for (sizes) |n| for (strides) |s| {
        const x = try ConstStrided(T).init(bx[0..span(n, s[0])], n, s[0]);
        const y = try Strided(T).init(by[0..span(n, s[1])], n, s[1]);
        try with(check.io, T, x, y, .low);
        for (0..n) |i| {
            const w = one(x.get(i));
            if (std.math.isNan(w)) try testing.expect(std.math.isNan(y.get(i))) else try testing.expectEqual(bits(T, w), bits(T, y.get(i)));
        }
    };
    if (comptime !test_io.hosted) return;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = (1 << 15) + 37;
    const x = try al.alloc(T, n);
    defer al.free(x);
    for (x, 0..) |*v, i| v.* = bx[i % bx.len];
    var outs: [test_io.worker_runs.len][]T = undefined;
    for (&outs) |*o| o.* = try al.alloc(T, n);
    defer for (outs) |o| al.free(o);
    // the same chunks at every count: only the workers differ
    const saved = threading.test_serial_max;
    threading.test_serial_max = 4096;
    defer threading.test_serial_max = saved;
    for (outs, 0..) |o, c| {
        try with(runs.io(c), T, .of(x), .of(o), .low);
    }
    try test_io.expectSameBytes(outs);
}

/// `with` at `.high`, and at `.low` where `low.available` says no, is
/// `plain` bit for bit, for each of `types`.
pub fn expectHighIsPlain(comptime plain: anytype, comptime with: anytype, comptime types: []const type) !void {
    const al = testing.allocator;
    inline for (types) |T| {
        const x = try al.alloc(T, 1001);
        defer al.free(x);
        const a = try al.alloc(T, 1001);
        defer al.free(a);
        const b = try al.alloc(T, 1001);
        defer al.free(b);
        check.fill(T, x, 12);
        try plain(check.io, T, .of(x), .of(a));
        try with(check.io, T, .of(x), .of(b), .high);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
        if (comptime !low.available(T)) {
            try with(check.io, T, .of(x), .of(b), .low);
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
        }
    }
}
