//! `check.zig`'s checks for the two-input `.low` forms (`with(io, T, a, b,
//! out, acc)`): the gap to an `f128` reference over pairs from each range,
//! exact special cases, and an element's bits wherever it falls.

const std = @import("std");
const rstd = @import("rstd");
const strided = rstd.math.kernels.blas.strided;
const check = @import("../../../blas/_test/check.zig");
const test_io = @import("../../../blas/_test/io.zig");
const threading = @import("../../../blas/threading/__root__.zig");
const low = @import("../util.zig");
const lc = @import("check.zig");

const testing = std.testing;
const ConstStrided = strided.ConstStrided;
const Strided = strided.Strided;

/// `with(a, b)` at `.low` within `bound` ulps of `ref(a, b)` in `f128`, `a`
/// a sweep of `[lo, hi]` and `b` the same points in another order, over
/// each pair of signs; the worst printed if not. Skipped where `.low` is the
/// plain function.
pub fn expectWithin(comptime T: type, comptime with: anytype, comptime ref: fn (f128, f128) f128, lo: T, hi: T, bound: f128) !void {
    return expectWithinEach(T, with, ref, .{ lo, hi }, .{ lo, hi }, bound);
}

/// `expectWithin` with `a` a sweep of `ra` and `b` one of `rb` in another
/// order.
pub fn expectWithinEach(comptime T: type, comptime with: anytype, comptime ref: fn (f128, f128) f128, ra: [2]T, rb: [2]T, bound: f128) !void {
    if (comptime !low.available(T)) return;
    const al = testing.allocator;
    const n = 20000;
    const a = try al.alloc(T, n);
    defer al.free(a);
    const b = try al.alloc(T, n);
    defer al.free(b);
    const s = try al.alloc(T, n);
    defer al.free(s);
    const out = try al.alloc(T, n);
    defer al.free(out);
    lc.sweep(T, s, rb[0], rb[1]);
    for ([_]T{ 1, -1 }) |sa| for ([_]T{ 1, -1 }) |sb| {
        lc.sweep(T, a, sa * ra[0], sa * ra[1]);
        // 7919 is prime to n: a permutation
        for (b, 0..) |*v, i| v.* = sb * s[(i * 7919) % n];
        try with(check.io, T, .of(a), .of(b), .of(out), .low);
        var worst: f128 = 0;
        var at: usize = 0;
        for (a, b, out, 0..) |p, q, g, i| {
            const u = lc.ulps(T, g, ref(p, q));
            if (u > worst) {
                worst = u;
                at = i;
            }
        }
        if (worst > bound) {
            std.debug.print("{s} ({e}, {e}): got {e}, want {e}, {d:.3} ulp\n", .{ @typeName(T), a[at], b[at], out[at], @as(f64, @floatCast(ref(a[at], b[at]))), @as(f64, @floatCast(worst)) });
            return error.TestUnexpectedResult;
        }
    };
}

/// `with(a, b)` at `.low` is `want` bit for bit at each pair, a NaN any NaN.
pub fn expectExact(comptime T: type, comptime with: anytype, a: []const T, b: []const T, want: []const T) !void {
    var out: [64]T = undefined;
    try with(check.io, T, .of(a), .of(b), .of(out[0..a.len]), .low);
    for (want, out[0..a.len]) |w, g| {
        if (std.math.isNan(w)) try testing.expect(std.math.isNan(g)) else try testing.expectEqual(lc.bits(T, w), lc.bits(T, g));
    }
}

const strides = [_][3]isize{ .{ 1, 1, 1 }, .{ 2, 1, 1 }, .{ 1, -3, 2 }, .{ -2, -1, 1 } };

/// `with` at `.low` gives each element `one(a, b)`'s bits in `@Vector`
/// blocks, tails and strided views, with NaNs, infinities, a subnormal and
/// `-0` among both inputs, and the same bytes at any worker count.
pub fn expectSameBits(comptime T: type, comptime with: anytype, comptime one: fn (T, T) T, scale: T) !void {
    const al = testing.allocator;
    const ba = try al.alloc(T, 3 * 3001);
    defer al.free(ba);
    const bb = try al.alloc(T, 3 * 3001);
    defer al.free(bb);
    const bo = try al.alloc(T, 3 * 3001);
    defer al.free(bo);
    lc.fillSpecial(T, ba, 11, scale);
    lc.fillSpecial(T, bb, 13, scale);
    // the specials of `b` a step off those of `a`
    std.mem.rotate(T, bb, 3);
    for (lc.sizes) |n| for (strides) |s| {
        const a = try ConstStrided(T).init(ba[0..lc.span(n, s[0])], n, s[0]);
        const b = try ConstStrided(T).init(bb[0..lc.span(n, s[1])], n, s[1]);
        const o = try Strided(T).init(bo[0..lc.span(n, s[2])], n, s[2]);
        try with(check.io, T, a, b, o, .low);
        for (0..n) |i| {
            const w = one(a.get(i), b.get(i));
            if (std.math.isNan(w)) try testing.expect(std.math.isNan(o.get(i))) else try testing.expectEqual(lc.bits(T, w), lc.bits(T, o.get(i)));
        }
    };
    if (comptime !test_io.hosted) return;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    const n = (1 << 15) + 37;
    const a = try al.alloc(T, n);
    defer al.free(a);
    const b = try al.alloc(T, n);
    defer al.free(b);
    for (a, b, 0..) |*p, *q, i| {
        p.* = ba[i % ba.len];
        q.* = bb[i % bb.len];
    }
    var outs: [test_io.worker_runs.len][]T = undefined;
    for (&outs) |*o| o.* = try al.alloc(T, n);
    defer for (outs) |o| al.free(o);
    // the same chunks at every count: only the workers differ
    const saved = threading.test_serial_max;
    threading.test_serial_max = 4096;
    defer threading.test_serial_max = saved;
    for (outs, 0..) |o, c| try with(runs.io(c), T, .of(a), .of(b), .of(o), .low);
    try test_io.expectSameBytes(outs);
}

/// `with` at `.high`, and at `.low` where `low.available` says no, is
/// `plain` bit for bit, for each of `types`.
pub fn expectHighIsPlain(comptime plain: anytype, comptime with: anytype, comptime types: []const type) !void {
    const al = testing.allocator;
    inline for (types) |T| {
        const a = try al.alloc(T, 1001);
        defer al.free(a);
        const b = try al.alloc(T, 1001);
        defer al.free(b);
        const p = try al.alloc(T, 1001);
        defer al.free(p);
        const q = try al.alloc(T, 1001);
        defer al.free(q);
        check.fill(T, a, 12);
        check.fill(T, b, 14);
        try plain(check.io, T, .of(a), .of(b), .of(p));
        try with(check.io, T, .of(a), .of(b), .of(q), .high);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(p), std.mem.sliceAsBytes(q));
        if (comptime !low.available(T)) {
            try with(check.io, T, .of(a), .of(b), .of(q), .low);
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(p), std.mem.sliceAsBytes(q));
        }
    }
}
