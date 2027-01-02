//! `../qz_complex_blocked.zig`'s blocked complex QZ against the unblocked
//! one: the generalized Schur form, `Q (S, P) Zᴴ = (H, T)`, and the
//! eigenvalues.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const gghrd_reduce = @import("../gghrd.zig");
const qz_complex = @import("../qz_complex.zig");
const qz_complex_blocked = @import("../qz_complex_blocked.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const Float = types.Float;

/// `x y wᴴ` against `m`: the largest entry of the difference.
fn residual(comptime T: type, al: std.mem.Allocator, x: Mat(T), y: Mat(T), w: Mat(T), m: Mat(T)) !Float(T) {
    const n = m.rows;
    const t = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t);
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, x.get(i, p), y.get(p, j)));
        t.at(i, j).* = s;
    };
    var worst: Float(T) = 0;
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, t.get(i, p), ops.conj(T, w.get(j, p))));
        worst = @max(worst, ops.abs1(T, ops.sub(T, s, m.get(i, j))));
    };
    return worst;
}

fn blockedCase(comptime T: type, n: usize, zero_diag: bool) !void {
    const F = Float(T);
    const al = testing.allocator;
    var mats: [8]Mat(T) = undefined;
    for (&mats) |*m| m.* = try ops.alloc(T, al, n, n);
    defer for (mats) |m| ops.free(T, al, m);
    const a0, const b0, const h, const t, const q, const z, const h2, const t2 = mats;
    check.fill(T, a0.ptr[0 .. n * n], n);
    check.fill(T, b0.ptr[0 .. n * n], 2 * n);
    for (0..n) |j| for (j + 1..n) |i| {
        b0.at(i, j).* = ops.zero(T);
    };
    if (zero_diag) b0.at(n / 2, n / 2).* = ops.zero(T);
    // to Hessenberg-triangular form, `Q` and `Z` from it
    h.copyFrom(a0);
    t.copyFrom(b0);
    try gghrd_reduce.gghrd(T, .from_identity, .from_identity, n, 0, n, h.slice(), n, t.slice(), n, q.slice(), n, z.slice(), n);
    h2.copyFrom(h);
    t2.copyFrom(t);
    const ab = try al.alloc(T, 4 * n);
    defer al.free(ab);
    try qz_complex_blocked.hgeqz(al, check.io, T, .schur_form, .accumulate, .accumulate, n, 0, n, h.slice(), n, t.slice(), n, ab[0..n], ab[n .. 2 * n], q.slice(), n, z.slice(), n);
    for (0..n) |j| {
        for (j + 1..n) |i| {
            try testing.expect(ops.isZero(T, h.get(i, j)));
            try testing.expect(ops.isZero(T, t.get(i, j)));
        }
        try testing.expect(t.get(j, j).im == 0 and t.get(j, j).re >= 0);
    }
    const tol = 60 * @as(F, @floatFromInt(n * n)) * std.math.floatEps(F) * @max(auxiliary.normMax(T, a0), auxiliary.normMax(T, b0), 1);
    try testing.expect(try residual(T, al, q, h, z, a0) <= tol);
    try testing.expect(try residual(T, al, q, t, z, b0) <= tol);
    // the eigenvalues as the unblocked QZ's
    var dummy = [_]T{ops.zero(T)};
    try qz_complex.hgeqzComplex(T, .eigenvalues, .none, .none, n, 0, n, h2.slice(), n, t2.slice(), n, ab[2 * n .. 3 * n], ab[3 * n ..], &dummy, 1, &dummy, 1);
    var infinite: usize = 0;
    for (ab[n .. 2 * n]) |x| {
        if (ops.abs(T, x) <= tol) infinite += 1;
    }
    if (zero_diag) try testing.expect(infinite >= 1);
    // in the chordal metric, `|α β2 - α2 β| / (|(α, β)| |(α2, β2)|)`, as near-infinite
    // eigenvalues (a tiny `β`) differ hugely in the plain one
    for (ab[0..n], ab[n .. 2 * n]) |x, y| {
        var best: F = std.math.inf(F);
        for (ab[2 * n .. 3 * n], ab[3 * n ..]) |x2, y2| {
            const num = ops.abs(T, ops.sub(T, ops.mul(T, x, y2), ops.mul(T, x2, y)));
            const den = std.math.hypot(ops.abs(T, x), ops.abs(T, y)) * std.math.hypot(ops.abs(T, x2), ops.abs(T, y2));
            best = @min(best, num / den);
        }
        try testing.expect(best <= @sqrt(std.math.floatEps(F)) * 1e2);
    }
}

test "blocked complex QZ: the generalized Schur form and the unblocked QZ's eigenvalues, n = 80 to 160" {
    inline for (.{ types.Complex64, types.Complex32 }) |T| {
        for ([_]usize{ 80, 120, 160 }) |n| {
            try blockedCase(T, n, false);
            try blockedCase(T, n, true);
        }
    }
}
