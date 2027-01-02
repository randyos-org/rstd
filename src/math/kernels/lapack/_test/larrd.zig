//! Tests: `larrd` (#1017) against the tridiagonal QR algorithm's
//! eigenvalues, as Reference-LAPACK 3.12.0's `dlarre.f` calls it: the
//! blocks from `larra`, Gershgorin intervals, `reltol` and `pivmin` as it
//! passes them; every range and order, random, split, graded and
//! Wilkinson matrices.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const tevd = @import("../tridiag_evd.zig");
const fixtures = @import("stebz.zig");
const splits = @import("../larra.zig");
const bisect = @import("../larrd.zig");

const testing = std.testing;
const Kind = fixtures.Kind;
const SpectrumOrder = @import("../interface.zig").SpectrumOrder;

fn fail(comptime F: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("larrd {s} {t} n {d}: {s} {any}\n", .{ @typeName(F), kind, n, what, value });
    return error.TestUnexpectedResult;
}

fn case(comptime F: type, kind: Kind, n: usize) !void {
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 8 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0 .. n - 1];
    const e2 = fbuf[2 * n ..][0 .. n - 1];
    const want = fbuf[3 * n ..][0..n];
    const gers = fbuf[4 * n ..][0 .. 2 * n];
    const w = fbuf[6 * n ..][0..n];
    const werr = fbuf[7 * n ..][0..n];
    const ubuf = try al.alloc(usize, 3 * n);
    defer al.free(ubuf);
    const isplit = ubuf[0..n];
    const iblock = ubuf[n..][0..n];
    const indexw = ubuf[2 * n ..][0..n];
    fixtures.tridiagonal(F, kind, d, e);
    @memcpy(want, d);
    const off = try al.dupe(F, e);
    defer al.free(off);
    try tevd.qrAlgorithm(F, want, off, null);
    auxiliary.lasrt(F, .increasing, want);

    // `dlarre.f`'s set-up: Gershgorin intervals, `pivmin`, the splits
    const eps = std.math.floatEps(F);
    var emax: F = 0;
    var tnrm: F = 0;
    for (0..n) |i| {
        const r = (if (i > 0) @abs(e[i - 1]) else 0) + (if (i + 1 < n) @abs(e[i]) else 0);
        gers[2 * i] = d[i] - r;
        gers[2 * i + 1] = d[i] + r;
        tnrm = @max(tnrm, @abs(d[i]), if (i + 1 < n) @abs(e[i]) else 0);
        if (i + 1 < n) emax = @max(emax, @abs(e[i]));
    }
    for (e2, e) |*s, x| s.* = x * x;
    const pivmin = std.math.floatMin(F) * @max(1, emax * emax);
    const nsplit = splits.larra(F, d, e, e2, eps, tnrm, isplit);
    const reltol = 4 * eps;
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const tol = 60 * eps * mx + std.math.floatMin(F) / eps;

    for ([_]SpectrumOrder{ .ascending, .by_block }) |order| {
        const r = try bisect.larrd(al, F, .all, order, gers, reltol, d, e, e2, pivmin, isplit[0..nsplit], w, werr, iblock, indexw);
        if (r.count != n or r.incomplete) return fail(F, kind, n, "all: found", r);
        // the block and index within it agree with `isplit`
        for (0..n) |k| {
            const b = iblock[k];
            const start = if (b == 0) 0 else isplit[b - 1];
            if (b >= nsplit or indexw[k] >= isplit[b] - start) return fail(F, kind, n, "block, index", .{ k, b, indexw[k] });
        }
        if (order == .ascending) {
            for (1..n) |k| if (w[k] < w[k - 1]) return fail(F, kind, n, "ascending at", k);
        } else auxiliary.lasrt(F, .increasing, w);
        for (w, want, werr) |x, y, er| if (!(@abs(x - y) <= er + tol)) return fail(F, kind, n, "all: eigenvalue", .{ x, y, er });
    }
    // `W⁺`'s pairs may be closer than bisection can split
    if (n < 4 or kind == .wilkinson) return;
    const first = n / 4;
    const last = n - 1 - n / 3;
    const r = try bisect.larrd(al, F, .{ .indices = .{ .first = first, .last = last } }, .ascending, gers, reltol, d, e, e2, pivmin, isplit[0..nsplit], w, werr, iblock, indexw);
    if (r.count != last - first + 1 or r.incomplete) return fail(F, kind, n, "indices: found", r);
    for (w[0..r.count], want[first .. last + 1], werr[0..r.count]) |x, y, er| if (!(@abs(x - y) <= er + tol)) return fail(F, kind, n, "indices: eigenvalue", .{ x, y });
    if (want[first] - want[first - 1] <= 4 * tol or want[last + 1] - want[last] <= 4 * tol) return;
    const lo = 0.5 * (want[first - 1] + want[first]);
    const hi = 0.5 * (want[last] + want[last + 1]);
    const v = try bisect.larrd(al, F, .{ .values = .{ .lo = lo, .hi = hi } }, .ascending, gers, reltol, d, e, e2, pivmin, isplit[0..nsplit], w, werr, iblock, indexw);
    if (v.count != last - first + 1) return fail(F, kind, n, "values: found", v);
    for (w[0..v.count], want[first .. last + 1], werr[0..v.count]) |x, y, er| if (!(@abs(x - y) <= er + tol)) return fail(F, kind, n, "values: eigenvalue", .{ x, y });
}

test "larrd: the QR algorithm's eigenvalues, every range and order, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for (std.meta.tags(Kind)) |kind| for ([_]usize{ 2, 5, 23, 60 }) |n| try case(F, kind, n);
    };
}

test "larrd: one row, bad ranges" {
    const al = testing.allocator;
    const d = [_]f64{3};
    const gers = [_]f64{ 3, 3 };
    var w: [1]f64 = undefined;
    var werr: [1]f64 = undefined;
    var iblock: [1]usize = undefined;
    var indexw: [1]usize = undefined;
    const isplit = [_]usize{1};
    const one = try bisect.larrd(al, f64, .all, .ascending, &gers, 1e-15, &d, &.{}, &.{}, 1e-300, &isplit, &w, &werr, &iblock, &indexw);
    try testing.expectEqual(@as(usize, 1), one.count);
    try testing.expectEqual(@as(f64, 3), w[0]);
    const none = try bisect.larrd(al, f64, .{ .values = .{ .lo = 3, .hi = 4 } }, .ascending, &gers, 1e-15, &d, &.{}, &.{}, 1e-300, &isplit, &w, &werr, &iblock, &indexw);
    try testing.expectEqual(@as(usize, 0), none.count);
    try testing.expectError(error.EmptyInterval, bisect.larrd(al, f64, .{ .values = .{ .lo = 4, .hi = 3 } }, .ascending, &gers, 1e-15, &d, &.{}, &.{}, 1e-300, &isplit, &w, &werr, &iblock, &indexw));
    try testing.expectError(error.IndexOutOfRange, bisect.larrd(al, f64, .{ .indices = .{ .first = 0, .last = 1 } }, .ascending, &gers, 1e-15, &d, &.{}, &.{}, 1e-300, &isplit, &w, &werr, &iblock, &indexw));
}
