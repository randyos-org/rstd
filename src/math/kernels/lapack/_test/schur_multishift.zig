//! `../schur_multishift.zig`'s multishift QR against `lahqr`, real and
//! complex: the Schur form, `Z T Zᴴ = H`, and the eigenvalues; `gees`
//! through it.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("../ops.zig");
const auxiliary = @import("../auxiliary.zig");
const schur_multishift = @import("../schur_multishift.zig");
const schur = @import("../schur.zig");

const testing = std.testing;
const check = @import("../../blas/_test/check.zig");
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;
const Values = schur_multishift.Values;

fn product(comptime T: type, out: Mat(T), x: Mat(T), y: Mat(T), yh: bool) void {
    const n = out.rows;
    for (0..n) |j| for (0..n) |i| {
        var s = ops.zero(T);
        for (0..n) |p| s = ops.add(T, s, ops.mul(T, x.get(i, p), if (yh) ops.conj(T, y.get(j, p)) else y.get(p, j)));
        out.at(i, j).* = s;
    };
}

/// Value `i` as `(re, im)`.
fn at(comptime T: type, w: Values(T), i: usize) [2]Float(T) {
    return if (comptime isComplex(T)) .{ w[i].re, w[i].im } else .{ w.re[i], w.im[i] };
}

/// Each of `w` matched to the nearest unmatched of `l`, within `tol`.
fn expectMatched(comptime T: type, w: Values(T), l: Values(T), n: usize, used: []bool, tol: Float(T)) !void {
    @memset(used, false);
    for (0..n) |i| {
        const a = at(T, w, i);
        var best: ?usize = null;
        var dist = std.math.inf(Float(T));
        for (0..n) |k| {
            const b = at(T, l, k);
            const e = @abs(a[0] - b[0]) + @abs(a[1] - b[1]);
            if (!used[k] and e < dist) {
                dist = e;
                best = k;
            }
        }
        try testing.expect(dist <= tol);
        used[best.?] = true;
    }
}

/// Room for `n` values of `T`.
fn values(comptime T: type, c: []T, f: []Float(T), n: usize) Values(T) {
    return if (comptime isComplex(T)) c[0..n] else .{ .re = f[0..n], .im = f[n .. 2 * n] };
}

fn multishiftCase(comptime T: type, n: usize, kind: usize) !void {
    const F = Float(T);
    const al = testing.allocator;
    const h0 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, h0);
    check.fill(T, h0.ptr[0 .. n * n], n + 31 * kind);
    // graded: rows and columns scaled by powers of 2
    if (kind == 1) for (0..n) |j| for (0..n) |i| {
        h0.at(i, j).* = ops.mulReal(T, h0.get(i, j), std.math.ldexp(@as(F, 1), @as(i32, @intCast(i % 7)) - @as(i32, @intCast(j % 5))));
    };
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        h0.at(i, j).* = ops.zero(T);
    };
    const t = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t);
    t.copyFrom(h0);
    const z = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, z);
    z.identity();
    const cbuf = try al.alloc(T, 2 * n);
    defer al.free(cbuf);
    const fbuf = try al.alloc(F, 4 * n);
    defer al.free(fbuf);
    const w = values(T, cbuf[0..n], fbuf[0 .. 2 * n], n);
    try testing.expectEqual(@as(usize, 0), try schur_multishift.multishift(al, check.io, T, true, t, z, w, 0, n));
    for (0..n) |j| for (@min(j + 2, n)..n) |i| {
        t.at(i, j).* = ops.zero(T);
    };
    // quasi-triangular (real) or triangular (complex)
    for (1..n - 1) |k| try testing.expect(ops.isZero(T, t.get(k, k - 1)) or ops.isZero(T, t.get(k + 1, k)));
    if (comptime isComplex(T)) for (1..n) |k| try testing.expect(ops.isZero(T, t.get(k, k - 1)));
    const t1 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t1);
    const t2 = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, t2);
    product(T, t1, z, t, false);
    product(T, t2, t1, z, true);
    const norm = @max(auxiliary.normMax(T, h0), 1);
    const tol = 128 * std.math.floatEps(F) * @sqrt(8 * @as(F, @floatFromInt(n))) * norm;
    for (0..n) |j| for (0..n) |i| {
        try testing.expect(ops.abs(T, ops.sub(T, t2.get(i, j), h0.get(i, j))) <= tol);
    };
    // the eigenvalues as `lahqr`'s
    const l = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, l);
    l.copyFrom(h0);
    const lw = values(T, cbuf[n..], fbuf[2 * n ..], n);
    try testing.expectEqual(@as(usize, 0), schur_multishift.lahqr(check.io, T, false, l, null, lw, 0, n));
    const used = try al.alloc(bool, n);
    defer al.free(used);
    try expectMatched(T, w, lw, n, used, @sqrt(std.math.floatEps(F)) * norm * 64);
}

test "multishift QR, real and complex: the Schur form and lahqr's eigenvalues, n = 75 to 200" {
    inline for (.{ f64, f32, types.Complex64, types.Complex32 }) |T| {
        for ([_]usize{ 75, 100, 150, 200 }) |n| for (0..2) |kind| try multishiftCase(T, n, kind);
    }
}

test "gees takes the multishift QR from routeFrom: A = Z T Zᴴ, T (quasi-)triangular" {
    const al = testing.allocator;
    inline for (.{ f64, f32, types.Complex64, types.Complex32 }) |T| {
        const F = Float(T);
        const n = schur_multishift.routeFrom(T) + 10;
        const a0 = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, a0);
        check.fill(T, a0.ptr[0 .. n * n], 7);
        const t = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, t);
        t.copyFrom(a0);
        const z = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, z);
        const cbuf = try al.alloc(T, n);
        defer al.free(cbuf);
        const fbuf = try al.alloc(F, 2 * n);
        defer al.free(fbuf);
        const w: schur.Eigenvalues(T) = if (comptime isComplex(T)) cbuf else .{ .re = fbuf[0..n], .im = fbuf[n..] };
        try testing.expectEqual(@as(usize, 0), try schur.gees(al, check.io, T, .compute, null, n, t.slice(), n, w, z.slice(), n, null));
        for (0..n) |j| for (@min(j + 2, n)..n) |i| try testing.expect(ops.isZero(T, t.get(i, j)));
        for (1..n - 1) |k| try testing.expect(ops.isZero(T, t.get(k, k - 1)) or ops.isZero(T, t.get(k + 1, k)));
        const t1 = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, t1);
        const t2 = try ops.alloc(T, al, n, n);
        defer ops.free(T, al, t2);
        product(T, t1, z, t, false);
        product(T, t2, t1, z, true);
        const tol = 256 * std.math.floatEps(F) * @as(F, @floatFromInt(n + 1)) * @max(auxiliary.normMax(T, a0), 1);
        for (0..n) |j| for (0..n) |i| try testing.expect(ops.abs(T, ops.sub(T, t2.get(i, j), a0.get(i, j))) <= tol);
    }
}
