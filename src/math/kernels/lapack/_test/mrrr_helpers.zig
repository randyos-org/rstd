//! Tests: MRRR's helpers (#1016), `laneg` and `larrc` against the QR
//! algorithm's eigenvalue counts, `larrk` against its eigenvalues, `larrr`'s
//! and `larra`'s tests on chosen matrices.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const tevd = @import("../tridiag_evd.zig");
const fixtures = @import("stebz.zig");
const negcount = @import("../laneg.zig");
const counts = @import("../larrc.zig");
const one_eigenvalue = @import("../larrk.zig");
const relative = @import("../larrr.zig");
const splits = @import("../larra.zig");

const testing = std.testing;
const Kind = fixtures.Kind;

fn fail(comptime F: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("mrrr helpers {s} {t} n {d}: {s} {any}\n", .{ @typeName(F), kind, n, what, value });
    return error.TestUnexpectedResult;
}

/// Eigenvalues below `x` in the ascending `w`.
fn below(comptime F: type, w: []const F, x: F) usize {
    var c: usize = 0;
    for (w) |v| c += @intFromBool(v < x);
    return c;
}

fn case(comptime F: type, kind: Kind, n: usize) !void {
    const al = testing.allocator;
    const buf = try al.alloc(F, 6 * n);
    defer al.free(buf);
    const d = buf[0..n];
    const e = buf[n..][0 .. n - 1];
    const w = buf[2 * n ..][0..n];
    const ld = buf[3 * n ..][0..n];
    const l = buf[4 * n ..][0 .. n - 1];
    const lld = buf[5 * n ..][0 .. n - 1];
    fixtures.tridiagonal(F, kind, d, e);
    @memcpy(w, d);
    const off = try al.dupe(F, e);
    defer al.free(off);
    try tevd.qrAlgorithm(F, w, off, null);
    auxiliary.lasrt(F, .increasing, w);
    const ulp = std.math.floatEps(F);
    const nf: F = @floatFromInt(n);
    var tnrm: F = 0;
    for (w) |v| tnrm = @max(tnrm, @abs(v));
    // a point's count is only certain away from the eigenvalues
    const margin = 64 * nf * ulp * tnrm + std.math.floatMin(F) / ulp;

    // `T - σ I = L D Lᵀ` at `σ` below the spectrum, `D` positive
    const sigma = w[0] - 0.25 * (w[n - 1] - w[0]) - 1;
    ld[0] = d[0] - sigma;
    for (0..n - 1) |i| {
        l[i] = e[i] / ld[i];
        ld[i + 1] = (d[i + 1] - sigma) - l[i] * e[i];
        lld[i] = l[i] * l[i] * ld[i];
    }
    const e2 = try al.alloc(F, n - 1);
    defer al.free(e2);
    for (e2, e) |*s, x| s.* = x * x;

    // points between neighbors far enough apart, and outside the spectrum
    var k: usize = 0;
    while (k <= n) : (k += 1) {
        const x = if (k == 0) w[0] - 1 else if (k == n) w[n - 1] + 1 else 0.5 * (w[k - 1] + w[k]);
        if (k > 0 and k < n and w[k] - w[k - 1] <= 4 * margin) continue;
        const want = below(F, w, x);
        for ([_]usize{ 0, n / 2, n - 1 }) |r| {
            const got = negcount.laneg(F, ld, lld, x - sigma, r);
            if (got != want) return fail(F, kind, n, "laneg", .{ k, r, got, want });
        }
        const lo = w[0] - 1;
        const t = counts.larrc(F, .tridiagonal, lo, x, d, e);
        if (t.count != want or t.left != 0) return fail(F, kind, n, "larrc T", .{ k, t });
        const f = counts.larrc(F, .factored, lo - sigma, x - sigma, ld, l);
        if (f.count != want or f.left != 0) return fail(F, kind, n, "larrc L D Lᵀ", .{ k, f });
    }

    // Gershgorin bounds, as `dlarre.f` takes them
    var gl = d[0];
    var gu = d[0];
    for (0..n) |i| {
        const r = (if (i > 0) @abs(e[i - 1]) else 0) + (if (i + 1 < n) @abs(e[i]) else 0);
        gl = @min(gl, d[i] - r);
        gu = @max(gu, d[i] + r);
    }
    const pivmin = std.math.floatMin(F) * @max(1, tnrm * tnrm);
    for (0..n) |iw| {
        const r = one_eigenvalue.larrk(F, iw, gl, gu, d, e2, pivmin, 4 * ulp);
        if (!r.converged) return fail(F, kind, n, "larrk unconverged", iw);
        if (!(@abs(r.w - w[iw]) <= r.werr + margin)) return fail(F, kind, n, "larrk", .{ iw, r.w, w[iw], r.werr });
    }
}

test "laneg, larrc and larrk: the QR algorithm's counts and eigenvalues, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for (std.meta.tags(Kind)) |kind| for ([_]usize{ 2, 5, 23, 60, 300 }) |n| try case(F, kind, n);
    };
}

test "larrr: relatively accurate for diagonally dominant T, not with a tiny or zero pivot" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        const d = [_]F{ 4, 3, 5, 2, 6 };
        const e = [_]F{ 0.5, 0.25, 1, 0.125 };
        try testing.expect(relative.larrr(F, &d, &e));
        // `e` too large against `sqrt|d(i) d(i + 1)|`
        const big = [_]F{ 0.5, 3, 1, 0.125 };
        try testing.expect(!relative.larrr(F, &d, &big));
        // a zero diagonal entry
        const z = [_]F{ 4, 0, 5, 2, 6 };
        try testing.expect(!relative.larrr(F, &z, &e));
        try testing.expect(relative.larrr(F, d[0..1], e[0..0]));
    };
}

test "larra: absolute and relative splits at negligible off-diagonals" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        const d = [_]F{ 4, 1e-6, 5, 2, 6, 3 };
        var e = [_]F{ 1, 1e-8, 2, 1e-12, 3 };
        var e2: [5]F = undefined;
        for (&e2, e) |*s, x| s.* = x * x;
        var isplit: [6]usize = undefined;
        // absolute: `|e| <= 1e-8 * 10`
        const a = splits.larra(F, &d, &e, &e2, -1e-8, 10, &isplit);
        try testing.expectEqual(@as(usize, 3), a);
        try testing.expectEqualSlices(usize, &.{ 2, 4, 6 }, isplit[0..3]);
        try testing.expectEqual(@as(F, 0), e[1]);
        try testing.expectEqual(@as(F, 0), e2[3]);
        try testing.expectEqual(@as(F, 1), e[0]);
        // relative: `1e-8` is not negligible against `1e-6 sqrt(1e-6 5)`
        e = .{ 1, 1e-8, 2, 1e-12, 3 };
        for (&e2, e) |*s, x| s.* = x * x;
        const r = splits.larra(F, &d, &e, &e2, 1e-6, 10, &isplit);
        try testing.expectEqual(@as(usize, 2), r);
        try testing.expectEqualSlices(usize, &.{ 4, 6 }, isplit[0..2]);
        try testing.expectEqual(@as(F, 1e-8), e[1]);
        // one row: one block
        try testing.expectEqual(@as(usize, 1), splits.larra(F, d[0..1], e[0..0], e2[0..0], 1e-6, 10, &isplit));
        try testing.expectEqual(@as(usize, 1), isplit[0]);
    };
}
