//! Tests: `stemr` (#1022), as Reference-LAPACK 3.12.0's
//! `TESTING/EIG/dchkst.f` checks `DSTEMR`: every range, with and without
//! vectors, the eigenvalues against the tridiagonal QR algorithm's and
//! `dstt22.f`-style residual and orthogonality ratios, real and complex
//! `Z`, random, split, graded and Wilkinson matrices; `n` 1 and 2; bad
//! arguments.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const tevd = @import("../tridiag_evd.zig");
const fixtures = @import("stebz.zig");
const larrv_test = @import("larrv.zig");
const mrrr = @import("../stemr.zig");

const testing = std.testing;
const Kind = fixtures.Kind;
const Float = types.Float;
const SpectrumRange = @import("../interface.zig").SpectrumRange;

fn fail(comptime T: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("stemr {s} {t} n {d}: {s} {any}\n", .{ @typeName(T), kind, n, what, value });
    return error.TestUnexpectedResult;
}

/// `stemr` for `range`, with and without vectors, against `want[first ..][0..count]`.
fn run(comptime T: type, kind: Kind, d0: []const Float(T), e0: []const Float(T), want: []const Float(T), range: SpectrumRange(Float(T)), first: usize, count: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const n = d0.len;
    const fbuf = try al.alloc(F, 4 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0..n];
    const w = fbuf[2 * n ..][0..n];
    const wv = fbuf[3 * n ..][0..n];
    const z = try al.alloc(T, n * n);
    defer al.free(z);
    const isuppz = try al.alloc([2]usize, n);
    defer al.free(isuppz);
    const ulp = std.math.floatEps(F);
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const tol = 60 * ulp * mx * @as(F, @floatFromInt(n)) + std.math.floatMin(F) / ulp;
    for ([_]bool{ false, true }) |tryrac| {
        // values only
        @memcpy(d, d0);
        @memcpy(e[0 .. n - 1], e0);
        const a = try mrrr.stemr(al, T, .none, range, n, d, e, w, &.{}, 1, &.{}, tryrac);
        if (a.count != count) return fail(T, kind, n, "count", .{ range, a.count });
        for (w[0..count], want[first..][0..count]) |x, y| if (!(@abs(x - y) <= tol)) return fail(T, kind, n, "eigenvalue", .{ range, x, y });
        // with vectors
        @memcpy(d, d0);
        @memcpy(e[0 .. n - 1], e0);
        const b = try mrrr.stemr(al, T, .compute, range, n, d, e, wv, z, n, isuppz, tryrac);
        if (b.count != count) return fail(T, kind, n, "count with vectors", .{ range, b.count });
        for (wv[0..count], want[first..][0..count]) |x, y| if (!(@abs(x - y) <= tol)) return fail(T, kind, n, "eigenvalue with vectors", .{ range, x, y });
        for (1..count) |k| if (wv[k] < wv[k - 1]) return fail(T, kind, n, "ascending", k);
        const q = larrv_test.ratios(T, d0, e0, wv, z, n, count);
        if (!(q[0] < larrv_test.bound(F) and q[1] < larrv_test.bound(F))) return fail(T, kind, n, "ratios", .{ range, q });
    }
}

fn case(comptime T: type, kind: Kind, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 3 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0 .. n - 1];
    const want = fbuf[2 * n ..][0..n];
    fixtures.tridiagonal(F, kind, d, e);
    @memcpy(want, d);
    const off = try al.dupe(F, e);
    defer al.free(off);
    try tevd.qrAlgorithm(F, want, off, null);
    auxiliary.lasrt(F, .increasing, want);
    try run(T, kind, d, e, want, .all, 0, n);
    if (n < 4 or kind == .wilkinson) return;
    const first = n / 4;
    const last = n - 1 - n / 3;
    try run(T, kind, d, e, want, .{ .indices = .{ .first = first, .last = last } }, first, last - first + 1);
    // the QR algorithm's eigenvalues are only absolutely accurate: ends
    // well clear of them
    const ulp = std.math.floatEps(F);
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const clear = 1e3 * ulp * mx * @as(F, @floatFromInt(n));
    if (want[first] - want[first - 1] <= clear or want[last + 1] - want[last] <= clear) return;
    const lo = 0.5 * (want[first - 1] + want[first]);
    const hi = 0.5 * (want[last] + want[last + 1]);
    try run(T, kind, d, e, want, .{ .values = .{ .lo = lo, .hi = hi } }, first, last - first + 1);
}

test "stemr: every range, with and without vectors, against the QR algorithm, every type" {
    inline for (lcheck.test_types) |T| {
        for (std.meta.tags(Kind)) |kind| for ([_]usize{ 1, 2, 3, 5, 23, 60, 130 }) |n| try case(T, kind, n);
    }
}

test "stemr: empty, bad ranges, short slices" {
    const al = testing.allocator;
    var d = [_]f64{ 2, 1, 3 };
    var e = [_]f64{ 1, 1, 0 };
    var w: [3]f64 = undefined;
    var z: [9]f64 = undefined;
    var isuppz: [3][2]usize = undefined;
    const none = try mrrr.stemr(al, f64, .compute, .all, 0, &d, &e, &w, &z, 3, &isuppz, true);
    try testing.expectEqual(@as(usize, 0), none.count);
    try testing.expectError(error.EmptyInterval, mrrr.stemr(al, f64, .none, .{ .values = .{ .lo = 2, .hi = 1 } }, 3, &d, &e, &w, &z, 3, &isuppz, true));
    try testing.expectError(error.IndexOutOfRange, mrrr.stemr(al, f64, .none, .{ .indices = .{ .first = 1, .last = 3 } }, 3, &d, &e, &w, &z, 3, &isuppz, true));
    try testing.expectError(error.SliceTooShort, mrrr.stemr(al, f64, .none, .all, 3, &d, e[0..2], &w, &z, 3, &isuppz, true));
    try testing.expectError(error.LeadingDimensionTooSmall, mrrr.stemr(al, f64, .compute, .all, 3, &d, &e, &w, &z, 2, &isuppz, true));
}
