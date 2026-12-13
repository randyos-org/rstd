//! The real QZ multishift sweep from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/gevd/qz_real/mod.rs`'s `laqz1`, `chase_bulge_2x2` and
//! `multishift_sweep` (LAPACK's `dlaqz1`, `dlaqz2` and `dlaqz4`). Shift
//! pairs `(sr ± i si) / ss` are introduced at the top of the
//! Hessenberg-triangular block `ilo..=ihi` of `(A, B)` and chased down as
//! 2 x 2 bulges a window at a time; each window's rotations gather in `QC`
//! and `ZC`, applied to the rest of `A`, `B`, `Q` and `Z` by `gemm`
//! (`qz_complex_sweep.window`). Indices are faer's: `ihi` inclusive.

const std = @import("std");
const ops = @import("ops.zig");
const gghrd_reduce = @import("gghrd.zig");
const qz_complex_sweep = @import("qz_complex_sweep.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;
const givens = gghrd_reduce.givens;

/// Rows `x` and `y` of `m`, columns `from..to`, rotated as faer's `rot_rows`.
pub fn rows(comptime F: type, m: Mat(F), c: F, s: F, x: usize, y: usize, from: usize, to: usize) void {
    for (from..to) |j| gghrd_reduce.rotPair(F, c, s, m.at(x, j), m.at(y, j));
}

/// Columns `x` and `y` of `m`, rows `from..to`, as faer's `rot_cols`.
pub fn cols(comptime F: type, m: Mat(F), c: F, s: F, x: usize, y: usize, from: usize, to: usize) void {
    for (from..to) |i| gghrd_reduce.rotPair(F, c, s, m.at(i, x), m.at(i, y));
}

/// `laqz1`: the first column of `(β1 A - (sr1) B) B⁻¹ (β2 A - (sr2) B)`
/// plus the imaginary part's term, for the leading 3 x 3 of `a` and `b`,
/// scaled; zero where it would overflow.
fn shiftColumn(comptime F: type, a: Mat(F), b: Mat(F), sr1: F, sr2: F, si: F, beta1: F, beta2: F) [3]F {
    const safmin = std.math.floatMin(F);
    const safmax = 1 / safmin;
    var w1 = beta1 * a.get(0, 0) - sr1 * b.get(0, 0);
    var w2 = beta1 * a.get(1, 0) - sr1 * b.get(1, 0);
    const scale1 = @sqrt(@abs(w1)) * @sqrt(@abs(w2));
    if (scale1 >= safmin and scale1 <= safmax) {
        w1 /= scale1;
        w2 /= scale1;
    }
    w2 /= b.get(1, 1);
    w1 = (w1 - b.get(0, 1) * w2) / b.get(0, 0);
    const scale2 = @sqrt(@abs(w1)) * @sqrt(@abs(w2));
    if (scale2 >= safmin and scale2 <= safmax) {
        w1 /= scale2;
        w2 /= scale2;
    }
    var v: [3]F = undefined;
    for (0..3) |i| v[i] = beta2 * (a.get(i, 0) * w1 + a.get(i, 1) * w2) - sr2 * (b.get(i, 0) * w1 + b.get(i, 1) * w2);
    v[0] = v[0] + si * si * b.get(0, 0) / scale1 / scale2;
    for (v) |x| {
        if (@abs(x) > safmax or std.math.isNan(x)) return .{ 0, 0, 0 };
    }
    return v;
}

/// `chase_bulge_2x2`: the 2 x 2 bulge at `k` one step down (or, at the
/// bottom, out), `istartm..istopm` the rows and columns updated; `Q`'s and
/// `Z`'s columns offset by `qstart` and `zstart`.
pub fn chase(comptime F: type, k: usize, istartm: usize, istopm: usize, ihi: usize, a: Mat(F), b: Mat(F), qstart: usize, q: Mat(F), zstart: usize, z: Mat(F)) void {
    var hs: [6]F = undefined;
    const h: Mat(F) = .{ .ptr = &hs, .rows = 2, .cols = 3, .ld = 2 };
    if (k + 2 == ihi) {
        h.copyFrom(b.sub(ihi - 1, ihi - 2, 2, 3));
        const g0 = givens(F, h.get(0, 0), h.get(1, 0));
        h.at(0, 0).* = g0.r;
        h.at(1, 0).* = 0;
        rows(F, h, g0.c, g0.s, 0, 1, 1, 3);
        const g1 = givens(F, h.get(1, 2), h.get(1, 1));
        cols(F, h, g1.c, g1.s, 2, 1, 0, 1);
        const g2 = givens(F, h.get(0, 1), h.get(0, 0));
        for ([_]Mat(F){ a, b }) |m| {
            cols(F, m, g1.c, g1.s, ihi, ihi - 1, istartm, ihi + 1);
            cols(F, m, g2.c, g2.s, ihi - 1, ihi - 2, istartm, ihi + 1);
        }
        b.at(ihi - 1, ihi - 2).* = 0;
        b.at(ihi, ihi - 2).* = 0;
        cols(F, z, g1.c, g1.s, ihi - zstart, ihi - 1 - zstart, 0, z.rows);
        cols(F, z, g2.c, g2.s, ihi - 1 - zstart, ihi - 2 - zstart, 0, z.rows);
        const g3 = givens(F, a.get(ihi - 1, ihi - 2), a.get(ihi, ihi - 2));
        a.at(ihi - 1, ihi - 2).* = g3.r;
        a.at(ihi, ihi - 2).* = 0;
        for ([_]Mat(F){ a, b }) |m| rows(F, m, g3.c, g3.s, ihi - 1, ihi, ihi - 1, istopm + 1);
        cols(F, q, g3.c, g3.s, ihi - 1 - qstart, ihi - qstart, 0, q.rows);
        const g4 = givens(F, b.get(ihi, ihi), b.get(ihi, ihi - 1));
        b.at(ihi, ihi).* = g4.r;
        b.at(ihi, ihi - 1).* = 0;
        cols(F, b, g4.c, g4.s, ihi, ihi - 1, istartm, ihi);
        cols(F, a, g4.c, g4.s, ihi, ihi - 1, istartm, ihi + 1);
        cols(F, z, g4.c, g4.s, ihi - zstart, ihi - zstart - 1, 0, z.rows);
        return;
    }
    h.copyFrom(b.sub(k + 1, k, 2, 3));
    const g0 = givens(F, h.get(0, 0), h.get(1, 0));
    h.at(0, 0).* = g0.r;
    h.at(1, 0).* = 0;
    rows(F, h, g0.c, g0.s, 0, 1, 0, 3);
    const g1 = givens(F, h.get(1, 2), h.get(1, 1));
    cols(F, h, g1.c, g1.s, 2, 1, 0, 1);
    const g2 = givens(F, h.get(0, 1), h.get(0, 0));
    cols(F, a, g1.c, g1.s, k + 2, k + 1, istartm, k + 4);
    cols(F, a, g2.c, g2.s, k + 1, k, istartm, k + 4);
    cols(F, b, g1.c, g1.s, k + 2, k + 1, istartm, k + 3);
    cols(F, b, g2.c, g2.s, k + 1, k, istartm, k + 3);
    cols(F, z, g1.c, g1.s, k + 2 - zstart, k + 1 - zstart, 0, z.rows);
    cols(F, z, g2.c, g2.s, k + 1 - zstart, k - zstart, 0, z.rows);
    b.at(k + 1, k).* = 0;
    b.at(k + 2, k).* = 0;
    const g3 = givens(F, a.get(k + 2, k), a.get(k + 3, k));
    a.at(k + 2, k).* = g3.r;
    a.at(k + 3, k).* = 0;
    const g4 = givens(F, a.get(k + 1, k), a.get(k + 2, k));
    a.at(k + 1, k).* = g4.r;
    a.at(k + 2, k).* = 0;
    for ([_]Mat(F){ a, b }) |m| {
        rows(F, m, g3.c, g3.s, k + 2, k + 3, k + 1, istopm + 1);
        rows(F, m, g4.c, g4.s, k + 1, k + 2, k + 1, istopm + 1);
    }
    cols(F, q, g3.c, g3.s, k + 2 - qstart, k + 3 - qstart, 0, q.rows);
    cols(F, q, g4.c, g4.s, k + 1 - qstart, k + 2 - qstart, 0, q.rows);
}

/// One sweep of the shift pairs `(sr ± i si) / ss` (conjugates adjacent,
/// realigned first as faer's) over the block `ilo..=ihi` of the
/// Hessenberg-triangular `(a, b)`; with `eigvals_only` only the block, else
/// every row and column; `q` and `z` (`n x n`), when given, times the
/// rotations. `qc` and `zc` are square workspace, as wide as the windows
/// wanted (at least `sr.len + 1`).
pub fn sweep(al: Allocator, io: Io, comptime F: type, eigvals_only: bool, ilo: usize, ihi: usize, sr: []F, si: []F, ss: []F, a: Mat(F), b: Mat(F), q: ?Mat(F), z: ?Mat(F), qc_all: Mat(F), zc_all: Mat(F)) Error!void {
    const n = a.rows;
    const nshifts = sr.len;
    if (nshifts < 2 or ilo >= ihi) return;
    const istartm = if (eigvals_only) ilo else 0;
    const istopm = if (eigvals_only) ihi else n - 1;
    const nblock_desired = qc_all.cols;
    // each pair's conjugates together
    var i: usize = 0;
    while (i + 2 < nshifts) : (i += 2) {
        if (si[i] != -si[i + 1]) for ([_][]F{ sr, si, ss }) |v| {
            const t = v[i];
            v[i] = v[i + 1];
            v[i + 1] = v[i + 2];
            v[i + 2] = t;
        };
    }
    const ns = nshifts / 2 * 2;
    const npos = @max(nblock_desired -| ns, 1);
    // the pairs in, each chased to the bottom of the top window
    {
        const qc = qc_all.sub(0, 0, ns + 1, ns + 1);
        const zc = zc_all.sub(0, 0, ns, ns);
        qc.identity();
        zc.identity();
        const a2 = a.sub(ilo, ilo, n - ilo, n - ilo);
        const b2 = b.sub(ilo, ilo, n - ilo, n - ilo);
        i = 0;
        while (i < ns) : (i += 2) {
            const v = shiftColumn(F, a.sub(ilo, ilo, 3, 3), b.sub(ilo, ilo, 3, 3), sr[i], sr[i + 1], si[i], ss[i], ss[i + 1]);
            const g1 = givens(F, v[1], v[2]);
            const g2 = givens(F, v[0], g1.r);
            for ([_]Mat(F){ a, b }) |m| {
                rows(F, m, g1.c, g1.s, ilo + 1, ilo + 2, ilo, ilo + ns);
                rows(F, m, g2.c, g2.s, ilo, ilo + 1, ilo, ilo + ns);
            }
            cols(F, qc, g1.c, g1.s, 1, 2, 0, qc.rows);
            cols(F, qc, g2.c, g2.s, 0, 1, 0, qc.rows);
            for (0..ns - (i + 1) - 1) |j| chase(F, j, 0, ns - 1, ihi - ilo, a2, b2, 0, qc, 0, zc);
        }
        try qz_complex_sweep.window(al, io, F, a, b, q, z, qc, zc, ilo, ilo + ns, ilo, ilo, istartm, istopm);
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
        // `i` from `ns - 1` down by 2, each pair's bulge `j` steps
        var p: usize = ns;
        while (p > 0) {
            p -= 1;
            if ((ns - 1 - p) % 2 != 0) continue;
            for (0..np) |j| chase(F, k + p + j - 1, istartb, istopb, ihi, a, b, k + 1, qc, k, zc);
        }
        try qz_complex_sweep.window(al, io, F, a, b, q, z, qc, zc, k + 1, k + ns + np, k, k + 1, istartm, istopm);
        k += np;
    }
    // the pairs out through the bottom
    {
        const qc = qc_all.sub(0, 0, ns, ns);
        const zc = zc_all.sub(0, 0, ns + 1, ns + 1);
        qc.identity();
        zc.identity();
        const istartb = ihi + 1 - ns;
        const istopb = ihi;
        i = 0;
        while (i < ns) : (i += 2) {
            const r = i + 1;
            for (ihi - r - 1..ihi - 1) |ishift| chase(F, ishift, istartb, istopb, ihi, a, b, ihi + 1 - ns, qc, ihi - ns, zc);
        }
        try qz_complex_sweep.window(al, io, F, a, b, q, z, qc, zc, ihi + 1 - ns, ihi + 1, ihi - ns, ihi + 1 - ns, istartm, istopm);
    }
}
