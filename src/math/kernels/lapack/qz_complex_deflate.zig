//! Complex QZ aggressive early deflation from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/gevd/qz_cplx/mod.rs`'s `aggressive_early_deflation`
//! (LAPACK's `zlaqz2`). The trailing `nw` window of the active block goes to
//! generalized Schur form, here by the unblocked QZ (`hgeqzComplex`; faer's
//! blocked driver is #939); eigenvalues whose spike entry is negligible
//! deflate, the rest move up; the spike is reduced back to one entry and the
//! window to Hessenberg-triangular form by `qz_complex_sweep.zig`'s bulge
//! chase, the rest of the pencil updated by `gemm`. Faer's `swap_qz` and
//! `reorder_qz` are here `tgex2Complex` (`ztgex2.f`), the same swap.

const std = @import("std");
const types = @import("../blas/types.zig");
const ops = @import("ops.zig");
const qz_complex = @import("qz_complex.zig");
const qz_complex_sweep = @import("qz_complex_sweep.zig");
const gghrd_reduce = @import("gghrd.zig");
const tgex2_swap = @import("tgex2.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const Mat = ops.Mat;
const Error = ops.Error;
const conj = ops.conj;
const givens = gghrd_reduce.givens;

/// The undeflated eigenvalues left as shifts (`ns`) and the deflated (`nd`).
pub const Deflation = struct { ns: usize, nd: usize };

/// The deflation of the window `ihi + 1 - nw..=ihi` of the
/// Hessenberg-triangular block `ilo..=ihi` of `(a, b)` (faer's indices,
/// `ihi` inclusive), its eigenvalues into `alpha`, `beta` at its rows;
/// `eigvals_only`, `q` and `z` as the sweep's; `qc`, `zc` square workspace
/// at least `nw` wide.
pub fn deflate(al: Allocator, io: Io, comptime T: type, eigvals_only: bool, ilo: usize, ihi: usize, nw: usize, a: Mat(T), b: Mat(T), q: ?Mat(T), z: ?Mat(T), alpha: []T, beta: []T, qc_all: Mat(T), zc_all: Mat(T)) Error!Deflation {
    const F = Float(T);
    const n = a.rows;
    const ulp = std.math.floatEps(F);
    const safmin = std.math.floatMin(F);
    const smlnum = safmin * (@as(F, @floatFromInt(n)) / ulp);
    const jw = @min(nw, ihi + 1 - ilo);
    const kwtop = ihi + 1 - jw;
    const s = if (kwtop == ilo) ops.zero(T) else a.get(kwtop, kwtop - 1);
    if (ihi == kwtop) {
        alpha[kwtop] = a.get(kwtop, kwtop);
        beta[kwtop] = b.get(kwtop, kwtop);
        if (ops.abs(T, s) <= @max(smlnum, ops.abs(T, a.get(kwtop, kwtop)) * ulp) and kwtop > ilo) a.at(kwtop, kwtop - 1).* = ops.zero(T);
    }
    const qc = qc_all.sub(0, 0, jw, jw);
    const zc = zc_all.sub(0, 0, jw, jw);
    qc.identity();
    zc.identity();
    const aw = a.sub(kwtop, kwtop, jw, jw);
    const bw = b.sub(kwtop, kwtop, jw, jw);
    // the window's generalized Schur form; a window the QZ leaves unfinished
    // keeps what it reached, as faer's (which has no failure)
    qz_complex.hgeqzComplex(T, .schur_form, .accumulate, .accumulate, jw, 0, jw, aw.slice(), aw.ld, bw.slice(), bw.ld, alpha[kwtop .. kwtop + jw], beta[kwtop .. kwtop + jw], qc.slice(), qc.ld, zc.slice(), zc.ld) catch |e| switch (e) {
        error.NoConvergence => {},
        // the window is in range and its slices sized here
        error.BlockOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
    };
    // the deflation test, bottom up, each undeflatable eigenvalue moved up
    // `kwbot` the last undeflated row, `kwtop - 1` (wrapping) when none is
    var kwbot: usize = kwtop -% 1;
    if (kwtop != ilo and !ops.isZero(T, s)) {
        kwbot = ihi;
        var k2: usize = 0;
        for (0..jw) |_| {
            var tempr = ops.abs(T, a.get(kwbot, kwbot));
            if (tempr == 0) tempr = ops.abs(T, s);
            if (ops.abs(T, ops.mul(T, s, qc.get(0, kwbot - kwtop))) < @max(smlnum, ulp * tempr)) {
                kwbot -%= 1;
            } else {
                reorder(T, aw, bw, qc, zc, kwbot - kwtop, k2);
                k2 += 1;
            }
        }
    }
    const nd = ihi -% kwbot;
    const ns = jw - nd;
    for (kwtop..ihi + 1) |k| {
        alpha[k] = a.get(k, k);
        beta[k] = b.get(k, k);
    }
    if (kwtop != ilo and !ops.isZero(T, s)) respike(T, a, b, qc, zc, s, ihi, kwtop, kwtop + ns, jw);
    // the rest of the pencil: `QCᴴ` right of the window, `ZC` above it
    const istartm = if (eigvals_only) ilo else 0;
    const istopm = if (eigvals_only) ihi else n - 1;
    if (istopm > ihi) for ([_]Mat(T){ a, b }) |m| try qz_complex_sweep.apply(al, io, T, m.sub(kwtop, ihi + 1, jw, istopm - ihi), qc, true);
    if (q) |qm| try qz_complex_sweep.apply(al, io, T, qm.sub(0, kwtop, n, jw), qc, false);
    if (kwtop > istartm) for ([_]Mat(T){ a, b }) |m| try qz_complex_sweep.apply(al, io, T, m.sub(istartm, kwtop, kwtop - istartm, jw), zc, false);
    if (z) |zm| try qz_complex_sweep.apply(al, io, T, zm.sub(0, kwtop, n, jw), zc, false);
    return .{ .ns = ns, .nd = nd };
}

/// `reorder_qz`: the eigenvalue at row `ifst` of the window to `ilst`, by
/// `ztgex2`'s swaps; a rejected swap leaves it where it stopped.
fn reorder(comptime T: type, a: Mat(T), b: Mat(T), q: Mat(T), z: Mat(T), ifst: usize, ilst: usize) void {
    var here = ifst;
    while (here < ilst) : (here += 1) {
        if (!tgex2_swap.tgex2Complex(T, true, true, a.rows, a.ptr, a.ld, b.ptr, b.ld, q.ptr, q.ld, z.ptr, z.ld, here)) return;
    }
    while (here > ilst) {
        here -= 1;
        if (!tgex2_swap.tgex2Complex(T, true, true, a.rows, a.ptr, a.ld, b.ptr, b.ld, q.ptr, q.ld, z.ptr, z.ld, here)) return;
    }
}

/// The spike `s conj(QC[0, :])` into column `kwtop - 1` for the undeflated
/// rows `kwtop..kwend`, reduced to its first entry by rotations from the
/// bottom, then the window back to Hessenberg-triangular form by chasing
/// the bulges this leaves (`chase_bulge_1x1`).
fn respike(comptime T: type, a: Mat(T), b: Mat(T), qc: Mat(T), zc: Mat(T), s: T, ihi: usize, kwtop: usize, kwend: usize, jw: usize) void {
    for (kwtop..kwend) |k| a.at(k, kwtop - 1).* = ops.mul(T, conj(T, qc.get(0, k - kwtop)), s);
    if (kwend == kwtop) return;
    const kwbot = kwend - 1;
    var k = kwbot;
    while (k > kwtop) {
        k -= 1;
        const g = givens(T, a.get(k, kwtop - 1), a.get(k + 1, kwtop - 1));
        a.at(k, kwtop - 1).* = g.r;
        a.at(k + 1, kwtop - 1).* = ops.zero(T);
        const k2 = @max(kwtop, k -| 1);
        for (k2..ihi + 1) |j| gghrd_reduce.rotPair(T, g.c, g.s, a.at(k, j), a.at(k + 1, j));
        for (k - 1..ihi + 1) |j| gghrd_reduce.rotPair(T, g.c, g.s, b.at(k, j), b.at(k + 1, j));
        for (0..qc.rows) |i| gghrd_reduce.rotPair(T, g.c, conj(T, g.s), qc.at(i, k - kwtop), qc.at(i, k + 1 - kwtop));
    }
    k = kwbot;
    while (k > kwtop) {
        k -= 1;
        for (k..kwbot) |k2| qz_complex_sweep.chase(T, k2, kwtop, kwtop + jw - 1, kwbot, a, b, qc, zc, kwtop, kwtop);
    }
}
