//! Tests: `lar1v` and `larrf` (#1020). `lar1v`'s vectors for the isolated
//! eigenvalues of `L D Lᵀ = T - σ I` against `T`'s residual, real and
//! complex; `larrf`'s child of a close pair (Wilkinson's `W⁺`), its
//! tridiagonal's eigenvalues the parent's shifted by its `σ`.

const std = @import("std");
const rstd = @import("rstd");
const auxiliary = @import("../auxiliary.zig");
const types = rstd.math.kernels.blas.types;
const check = @import("../../blas/_test/check.zig");
const lcheck = @import("check.zig");
const tevd = @import("../tridiag_evd.zig");
const fixtures = @import("stebz.zig");
const twisted = @import("../lar1v.zig");
const child = @import("../larrf.zig");

const testing = std.testing;
const Kind = fixtures.Kind;
const Float = types.Float;

fn fail(comptime T: type, kind: Kind, n: usize, what: []const u8, value: anytype) error{TestUnexpectedResult} {
    check.say("lar1v, larrf {s} {t} n {d}: {s} {any}\n", .{ @typeName(T), kind, n, what, value });
    return error.TestUnexpectedResult;
}

/// `T`'s ascending eigenvalues by the QR algorithm.
fn eigenvalues(comptime F: type, d: []const F, e: []const F, out: []F) !void {
    @memcpy(out, d);
    const off = try testing.allocator.dupe(F, e);
    defer testing.allocator.free(off);
    try tevd.qrAlgorithm(F, out, off, null);
    auxiliary.lasrt(F, .increasing, out);
}

/// `L D Lᵀ = T - σ I`: `ld` its `D`, `l`, `ldv = L D`, `lld = L² D`.
fn factor(comptime F: type, d: []const F, e: []const F, sigma: F, dd: []F, l: []F, ldv: []F, lld: []F) void {
    dd[0] = d[0] - sigma;
    for (0..d.len - 1) |i| {
        l[i] = e[i] / dd[i];
        dd[i + 1] = (d[i + 1] - sigma) - l[i] * e[i];
        ldv[i] = l[i] * dd[i];
        lld[i] = l[i] * ldv[i];
    }
}

fn vectors(comptime T: type, kind: Kind, n: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 12 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0 .. n - 1];
    const want = fbuf[2 * n ..][0..n];
    const dd = fbuf[3 * n ..][0..n];
    const l = fbuf[4 * n ..][0 .. n - 1];
    const ldv = fbuf[5 * n ..][0 .. n - 1];
    const lld = fbuf[6 * n ..][0 .. n - 1];
    const work = fbuf[7 * n ..][0 .. 4 * n];
    const zr = fbuf[11 * n ..][0..n];
    const z = try al.alloc(T, n);
    defer al.free(z);
    fixtures.tridiagonal(F, kind, d, e);
    try eigenvalues(F, d, e, want);
    const eps = std.math.floatEps(F);
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const sigma = want[0] - 0.25 * (want[n - 1] - want[0]) - mx * 0.01;
    factor(F, d, e, sigma, dd, l, ldv, lld);
    const pivmin = std.math.floatMin(F) * @max(1, mx * mx);
    const nf: F = @floatFromInt(n);
    for (0..n) |k| {
        // isolated: a relative gap above 1e-3 to each neighbor
        const gap = @min(if (k > 0) want[k] - want[k - 1] else mx, if (k + 1 < n) want[k + 1] - want[k] else mx);
        if (gap <= 1e-3 * mx) continue;
        // the twist found, then that twist given, as `larrv` passes it back
        var found: ?usize = null;
        for (0..2) |pass| {
            const twist: ?usize = if (pass == 0) null else found;
            @memset(z, if (comptime types.isComplex(T)) .{ .re = 7, .im = 7 } else 7);
            const v = twisted.lar1v(T, 0, n - 1, want[k] - sigma, dd, l, ldv, lld, pivmin, 0, z, true, twist, work);
            if (twist) |t| if (v.r != t) return fail(T, kind, n, "twist", .{ k, v.r });
            found = v.r;
            if (v.isuppz[0] != 0 or v.isuppz[1] != n - 1) return fail(T, kind, n, "support", .{ k, v.isuppz });
            for (z, zr) |c, *x| x.* = if (comptime types.isComplex(T)) blk: {
                if (c.im != 0) return fail(T, kind, n, "imaginary", k);
                break :blk c.re;
            } else c;
            if (zr[v.r] != 1) return fail(T, kind, n, "z at r", k);
            var ztz: F = 0;
            for (zr) |x| ztz += x * x;
            if (!(@abs(ztz - v.ztz) <= 8 * nf * eps * ztz)) return fail(T, kind, n, "ztz", .{ k, ztz, v.ztz });
            // `‖(T - λ I) z‖ / ‖z‖`
            var res: F = 0;
            for (0..n) |i| {
                var r = (d[i] - want[k]) * zr[i];
                if (i > 0) r += e[i - 1] * zr[i - 1];
                if (i + 1 < n) r += e[i] * zr[i + 1];
                res = @max(res, @abs(r));
            }
            res /= @sqrt(ztz);
            if (!(res <= 64 * nf * eps * mx)) return fail(T, kind, n, "residual", .{ k, res });
        }
    }
}

test "lar1v: eigenvectors of isolated eigenvalues, real and complex, every type" {
    inline for (lcheck.test_types) |T| {
        for ([_]Kind{ .random, .graded, .wilkinson }) |kind| for ([_]usize{ 2, 5, 23, 60 }) |n| try vectors(T, kind, n);
    }
}

fn pair(comptime F: type, n: usize) !void {
    const al = testing.allocator;
    const fbuf = try al.alloc(F, 16 * n);
    defer al.free(fbuf);
    const d = fbuf[0..n];
    const e = fbuf[n..][0 .. n - 1];
    const want = fbuf[2 * n ..][0..n];
    const dd = fbuf[3 * n ..][0..n];
    const l = fbuf[4 * n ..][0 .. n - 1];
    const ldv = fbuf[5 * n ..][0 .. n - 1];
    const lld = fbuf[6 * n ..][0 .. n - 1];
    const w = fbuf[7 * n ..][0..n];
    const werr = fbuf[8 * n ..][0..n];
    const wgap = fbuf[9 * n ..][0..n];
    const dplus = fbuf[10 * n ..][0..n];
    const lplus = fbuf[11 * n ..][0 .. n - 1];
    const work = fbuf[12 * n ..][0 .. 2 * n];
    const cd = fbuf[14 * n ..][0..n];
    const ce = fbuf[15 * n ..][0 .. n - 1];
    const got = try al.alloc(F, n);
    defer al.free(got);
    fixtures.tridiagonal(F, .wilkinson, d, e);
    try eigenvalues(F, d, e, want);
    const eps = std.math.floatEps(F);
    const mx = @max(@abs(want[0]), @abs(want[n - 1]));
    const spdiam = want[n - 1] - want[0];
    const sigma = want[0] - 0.25 * spdiam;
    factor(F, d, e, sigma, dd, l, ldv, lld);
    for (want, w, werr) |x, *v, *er| {
        v.* = x - sigma;
        er.* = 4 * eps * mx;
    }
    for (0..n) |i| wgap[i] = if (i + 1 < n) @max(0, w[i + 1] - werr[i + 1] - w[i] - werr[i]) else spdiam;
    // `W⁺`'s top pair, the closest
    const k = n - 2;
    const pivmin = std.math.floatMin(F) * @max(1, mx * mx);
    const s = try child.larrf(F, dd, l, ldv, k, k + 1, w, wgap, werr, spdiam, wgap[k - 1], spdiam, pivmin, dplus, lplus, work);
    // just outside the pair
    if (!(s < w[k] or s > w[k + 1])) return fail(F, .wilkinson, n, "sigma inside", .{ s, w[k], w[k + 1] });
    // the child's tridiagonal: `L+ D+ L+ᵀ`
    for (0..n) |i| cd[i] = dplus[i] + if (i > 0) lplus[i - 1] * lplus[i - 1] * dplus[i - 1] else 0;
    for (0..n - 1) |i| ce[i] = lplus[i] * dplus[i];
    try eigenvalues(F, cd, ce, got);
    const tol = 64 * @as(F, @floatFromInt(n)) * eps * (mx + @abs(sigma) + @abs(s));
    for (got, w) |x, y| if (!(@abs(x - (y - s)) <= tol)) return fail(F, .wilkinson, n, "child eigenvalue", .{ x, y - s });
}

test "larrf: a close pair's child representation, every real type" {
    inline for (lcheck.test_types) |F| if (comptime !types.isComplex(F)) {
        for ([_]usize{ 11, 21, 41 }) |n| try pair(F, n);
    };
}
