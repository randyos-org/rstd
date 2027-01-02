//! Tests: `larrb` and `larrj` (#1018): approximations of the QR
//! algorithm's eigenvalues, some off their intervals, refined to the asked
//! tolerance; `larrb` on `L D Lᵀ = T - σ I`, `larrj` on `T`, a run of the
//! indices or every one, random, split, graded and Wilkinson matrices.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const tevd = @import("../tridiag_evd.zig");
const fixtures = @import("stebz.zig");
const refine_ldl = @import("../larrb.zig");
const refine_t = @import("../larrj.zig");

const testing = std.testing;
const Kind = fixtures.Kind;

fn fail(comptime F: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("larrb, larrj {s} {t} n {d}: {s} {any}\n", .{ @typeName(F), kind, n, what, value });
    return error.TestUnexpectedResult;
}

/// `w` near `want`, every third one off its interval, `werr` the half-width.
fn start(comptime F: type, want: []const F, shift: F, h: F, w: []F, werr: []F) void {
    for (want, w, werr, 0..) |x, *v, *er, i| {
        const off: F = switch (i % 3) {
            0 => 0.5,
            1 => -0.25,
            else => 3,
        };
        v.* = x - shift + off * h;
        er.* = h;
    }
}

fn case(comptime F: type, kind: Kind, n: usize) !void {
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 10 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0 .. n - 1];
    const e2 = fbuf[2 * n ..][0 .. n - 1];
    const want = fbuf[3 * n ..][0..n];
    const w = fbuf[4 * n ..][0..n];
    const werr = fbuf[5 * n ..][0..n];
    const wgap = fbuf[6 * n ..][0..n];
    const ld = fbuf[7 * n ..][0..n];
    const lld = fbuf[8 * n ..][0 .. n - 1];
    const work = try al.alloc([2]F, n);
    defer al.free(work);
    const link = try al.alloc(isize, n);
    defer al.free(link);
    fixtures.tridiagonal(F, kind, d, e);
    @memcpy(want, d);
    const off = try al.dupe(F, e);
    defer al.free(off);
    try tevd.qrAlgorithm(F, want, off, null);
    auxiliary.lasrt(F, .increasing, want);
    for (e2, e) |*s, x| s.* = x * x;
    const eps = std.math.floatEps(F);
    const spdiam = want[n - 1] - want[0] + 1;
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const tol = 60 * eps * mx + std.math.floatMin(F) / eps;
    const pivmin = std.math.floatMin(F) * @max(1, mx * mx);
    const h = 1e-3 * spdiam / @as(F, @floatFromInt(n));
    const rtol = 4 * eps;

    // `T` itself: every index, then a middle run with an offset
    start(F, want, 0, h, w, werr);
    refine_t.larrj(F, d, e2, 0, n - 1, rtol, 0, w, werr, work, link, pivmin, spdiam);
    for (w, want, werr, 0..) |x, y, er, i| if (!(@abs(x - y) <= er + tol)) return fail(F, kind, n, "larrj", .{ i, x, y, er });
    const first = n / 3;
    const last = n - 1 - n / 4;
    start(F, want, 0, h, w, werr);
    refine_t.larrj(F, d, e2, first, last, rtol, first, w, werr, work, link, pivmin, spdiam);
    for (w[0 .. last - first + 1], want[first .. last + 1], werr[0 .. last - first + 1], first..) |x, y, er, i| if (!(@abs(x - y) <= er + tol)) return fail(F, kind, n, "larrj run", .{ i, x, y, er });

    // `L D Lᵀ = T - σ I`, `σ` below the spectrum
    const sigma = want[0] - 0.25 * spdiam;
    ld[0] = d[0] - sigma;
    for (0..n - 1) |i| {
        const l = e[i] / ld[i];
        ld[i + 1] = (d[i + 1] - sigma) - l * e[i];
        lld[i] = l * l * ld[i];
    }
    for ([_]?usize{ null, n / 2 }) |twist| {
        start(F, want, sigma, h, w, werr);
        for (0..n) |i| wgap[i] = if (i + 1 < n) @max(0, (w[i + 1] - werr[i + 1]) - (w[i] + werr[i])) else spdiam;
        refine_ldl.larrb(F, ld, lld, 0, n - 1, rtol, rtol, 0, w, wgap, werr, work, link, pivmin, spdiam, twist);
        for (w, want, werr, 0..) |x, y, er, i| if (!(@abs(x - (y - sigma)) <= er + tol)) return fail(F, kind, n, "larrb", .{ i, x, y - sigma, er });
        for (0..n - 1) |i| if (wgap[i] != @max(0, w[i + 1] - werr[i + 1] - w[i] - werr[i])) return fail(F, kind, n, "larrb gap", i);
    }
}

test "larrb and larrj: approximations refined to the QR algorithm's eigenvalues, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for (std.meta.tags(Kind)) |kind| for ([_]usize{ 2, 5, 23, 60 }) |n| try case(F, kind, n);
    };
}
