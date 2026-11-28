//! The complex QZ multishift sweep from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/gevd/qz_cplx/mod.rs`'s `chase_bulge_1x1` and
//! `multishift_sweep` (LAPACK's `zlaqz1` and `zlaqz3`). `ns` shifts
//! `alpha / beta` are introduced at the top of the Hessenberg-triangular
//! block `ilo..=ihi` of `(A, B)` and chased down as 1 x 1 bulges a window at
//! a time, each window's rotations gathered in `QC` and `ZC` and applied to
//! the rest of `A`, `B`, `Q` and `Z` by `gemm`. Indices are faer's: `ihi`
//! inclusive.

const std = @import("std");
const types = @import("../blas/types.zig");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const gghrd_reduce = @import("gghrd.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const Mat = ops.Mat;
const Error = ops.Error;
const conj = ops.conj;
const givens = gghrd_reduce.givens;

/// Columns `x` and `y` of `m`, rows `from..to`, rotated as faer's `rot` on
/// them: `x := c x + s y`, `y := c y - conj(s) x`.
fn cols(comptime T: type, m: Mat(T), c: Float(T), s: T, x: usize, y: usize, from: usize, to: usize) void {
    if (from >= to) return;
    for (from..to) |i| gghrd_reduce.rotPair(T, c, s, m.at(i, x), m.at(i, y));
}

/// Rows `x` and `y` of `m`, columns `from..to`, the same way.
fn rows(comptime T: type, m: Mat(T), c: Float(T), s: T, x: usize, y: usize, from: usize, to: usize) void {
    if (from >= to) return;
    for (from..to) |j| gghrd_reduce.rotPair(T, c, s, m.at(x, j), m.at(y, j));
}

/// `chase_bulge_1x1`: the bulge at `k` one step down, `istartm..istopm`
/// the rows and columns updated; `Q`'s and `Z`'s columns offset by `qstart`
/// and `zstart`.
pub fn chase(comptime T: type, k: usize, istartm: usize, istopm: usize, ihi: usize, a: Mat(T), b: Mat(T), q: Mat(T), z: Mat(T), qstart: usize, zstart: usize) void {
    if (k + 1 == ihi) {
        const g = givens(T, b.get(ihi, ihi), b.get(ihi, ihi - 1));
        b.at(ihi, ihi).* = g.r;
        b.at(ihi, ihi - 1).* = ops.zero(T);
        cols(T, b, g.c, g.s, ihi, ihi - 1, istartm, ihi);
        cols(T, a, g.c, g.s, ihi, ihi - 1, istartm, ihi + 1);
        cols(T, z, g.c, g.s, ihi - zstart, ihi - 1 - zstart, 0, z.rows);
        return;
    }
    const g = givens(T, b.get(k + 1, k + 1), b.get(k + 1, k));
    b.at(k + 1, k + 1).* = g.r;
    b.at(k + 1, k).* = ops.zero(T);
    cols(T, a, g.c, g.s, k + 1, k, istartm, k + 3);
    cols(T, b, g.c, g.s, k + 1, k, istartm, k + 1);
    cols(T, z, g.c, g.s, k + 1 - zstart, k - zstart, 0, z.rows);
    const h = givens(T, a.get(k + 1, k), a.get(k + 2, k));
    a.at(k + 1, k).* = h.r;
    a.at(k + 2, k).* = ops.zero(T);
    rows(T, a, h.c, h.s, k + 1, k + 2, k + 1, istopm + 1);
    rows(T, b, h.c, h.s, k + 1, k + 2, k + 1, istopm + 1);
    cols(T, q, h.c, conj(T, h.s), k + 1 - qstart, k + 2 - qstart, 0, q.rows);
}

/// `m := u ᴴ m` (`left`) or `m := m u`, through a temporary of `m`'s shape.
pub fn apply(al: Allocator, io: Io, comptime T: type, m: Mat(T), u: Mat(T), left: bool) Error!void {
    if (m.rows == 0 or m.cols == 0) return;
    const t = try ops.alloc(T, al, m.rows, m.cols);
    defer ops.free(T, al, t);
    const one = ops.one(T);
    const zero = ops.zero(T);
    if (left) {
        try blas_calls.gemm(al, io, T, .c, .n, one, u, m, zero, t);
    } else try blas_calls.gemm(al, io, T, .n, .n, one, m, u, zero, t);
    m.copyFrom(t);
}

/// One sweep of the shifts `alpha[i] / beta[i]` over the block `ilo..=ihi`
/// of the Hessenberg-triangular `(a, b)`; with `eigvals_only` only the
/// block, else every row and column; `q` and `z` (`n x n`), when given,
/// times the rotations. `qc` and `zc` are square workspace, as wide as the
/// windows wanted (at least `alpha.len + 1`).
pub fn sweep(al: Allocator, io: Io, comptime T: type, eigvals_only: bool, ilo: usize, ihi: usize, alpha: []const T, beta: []const T, a: Mat(T), b: Mat(T), q: ?Mat(T), z: ?Mat(T), qc_all: Mat(T), zc_all: Mat(T)) Error!void {
    const F = Float(T);
    const safmin = std.math.floatMin(F);
    const safmax = 1 / safmin;
    const nblock_desired = qc_all.cols;
    const n = a.rows;
    const istartm = if (eigvals_only) ilo else 0;
    const istopm = if (eigvals_only) ihi else n - 1;
    const ns = alpha.len;
    const npos = @max(nblock_desired -| ns, 1);
    // the shifts in, each chased to the bottom of the top window
    {
        const qc = qc_all.sub(0, 0, ns + 1, ns + 1);
        const zc = zc_all.sub(0, 0, ns, ns);
        qc.identity();
        zc.identity();
        const a2 = a.sub(ilo, ilo, n - ilo, n - ilo);
        const b2 = b.sub(ilo, ilo, n - ilo, n - ilo);
        for (0..ns) |i| {
            const scale = @sqrt(ops.abs(T, alpha[i])) * @sqrt(ops.abs(T, beta[i]));
            const ok = scale >= safmin and scale <= safmax;
            const al_i = if (ok) ops.mulReal(T, alpha[i], 1 / scale) else alpha[i];
            const be_i = if (ok) ops.mulReal(T, beta[i], 1 / scale) else beta[i];
            var t2 = ops.sub(T, ops.mul(T, be_i, a.get(ilo, ilo)), ops.mul(T, al_i, b.get(ilo, ilo)));
            var t3 = ops.mul(T, be_i, a.get(ilo + 1, ilo));
            if (ops.abs(T, t2) > safmax or ops.abs(T, t3) > safmax) {
                t2 = ops.one(T);
                t3 = ops.zero(T);
            }
            const g = givens(T, t2, t3);
            rows(T, a, g.c, g.s, ilo, ilo + 1, ilo, ilo + ns);
            rows(T, b, g.c, g.s, ilo, ilo + 1, ilo, ilo + ns);
            cols(T, qc, g.c, conj(T, g.s), 0, 1, 0, ns + 1);
            for (0..ns - i - 1) |j| chase(T, j, 0, ns - 1, ihi - ilo, a2, b2, qc, zc, 0, 0);
        }
        // `QCᴴ` on the rows right of the window, `Q QC`; `ZC` above it, `Z ZC`
        const width = (istopm + 1) -| (ilo + ns);
        if (width > 0) for ([_]Mat(T){ a, b }) |m| try apply(al, io, T, m.sub(ilo, ilo + ns, ns + 1, width), qc, true);
        if (q) |qm| try apply(al, io, T, qm.sub(0, ilo, n, ns + 1), qc, false);
        const height = ilo -| istartm;
        if (height > 0) for ([_]Mat(T){ a, b }) |m| try apply(al, io, T, m.sub(istartm, ilo, height, ns), zc, false);
        if (z) |zm| try apply(al, io, T, zm.sub(0, ilo, n, ns), zc, false);
    }
    // the chain down a window at a time
    var k = ilo;
    while (k < ihi - ns) {
        const np = @min(ihi - ns - k, npos);
        const nblock = ns + np;
        const istartb = k + 1;
        const istopb = k + nblock - 1;
        const qc = qc_all.sub(0, 0, nblock, nblock);
        const zc = zc_all.sub(0, 0, nblock, nblock);
        qc.identity();
        zc.identity();
        var i = ns;
        while (i > 0) {
            i -= 1;
            for (0..np) |j| chase(T, k + i + j, istartb, istopb, ihi, a, b, qc, zc, k + 1, k);
        }
        const width = (istopm + 1) -| (k + ns + np);
        if (width > 0) for ([_]Mat(T){ a, b }) |m| try apply(al, io, T, m.sub(k + 1, k + ns + np, ns + np, width), qc, true);
        if (q) |qm| try apply(al, io, T, qm.sub(0, k + 1, n, ns + np), qc, false);
        const height = (k + 1) -| istartm;
        if (height > 0) for ([_]Mat(T){ a, b }) |m| try apply(al, io, T, m.sub(istartm, k, height, nblock), zc, false);
        if (z) |zm| try apply(al, io, T, zm.sub(0, k, n, nblock), zc, false);
        k += np;
    }
    // the shifts out through the bottom
    {
        const qc = qc_all.sub(0, 0, ns, ns);
        const zc = zc_all.sub(0, 0, ns + 1, ns + 1);
        qc.identity();
        zc.identity();
        const istartb = ihi - ns + 1;
        const istopb = ihi;
        for (1..ns + 1) |i| {
            for (ihi - i..ihi) |ishift| chase(T, ishift, istartb, istopb, ihi, a, b, qc, zc, ihi - ns + 1, ihi - ns);
        }
        const width = istopm -| ihi;
        if (width > 0) for ([_]Mat(T){ a, b }) |m| try apply(al, io, T, m.sub(ihi + 1 - ns, ihi + 1, ns, width), qc, true);
        if (q) |qm| try apply(al, io, T, qm.sub(0, ihi - ns + 1, n, ns), qc, false);
        const height = (ihi + 1) -| (ns + istartm);
        if (height > 0) for ([_]Mat(T){ a, b }) |m| try apply(al, io, T, m.sub(istartm, ihi - ns, height, ns + 1), zc, false);
        if (z) |zm| try apply(al, io, T, zm.sub(0, ihi - ns, n, ns + 1), zc, false);
    }
}
