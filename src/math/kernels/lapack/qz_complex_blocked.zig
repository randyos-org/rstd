//! The complex QZ's blocked driver from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/gevd/qz_cplx/mod.rs`'s `hessenberg_to_qz_blocked`
//! (LAPACK's `zlaqz0`) with `GeneralizedSchurParams`' defaults: each pass
//! deflates the block's ends and chases zeros off `T`'s diagonal, then an
//! aggressive early deflation (`qz_complex_deflate.zig`) and, unless it
//! deflated enough, a multishift sweep (`qz_complex_sweep.zig`); the
//! unblocked QZ (`qz_complex.zig`) finishes the block, and runs it alone
//! below `blocking_threshold`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const scratch_arena = @import("scratch_arena.zig");
const auxiliary = @import("auxiliary.zig");
const qz_complex = @import("qz_complex.zig");
const qz_complex_sweep = @import("qz_complex_sweep.zig");
const qz_complex_deflate = @import("qz_complex_deflate.zig");
const schur_multishift = @import("schur_multishift.zig");
const gghrd_reduce = @import("gghrd.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Mat = ops.Mat;
const conj = ops.conj;
const givens = gghrd_reduce.givens;
const rotPair = gghrd_reduce.rotPair;
const SchurJob = qz_complex.SchurJob;
const SchurVectors = qz_complex.SchurVectors;

/// `GeneralizedSchurParams::auto`'s `blocking_threshold`: the unblocked QZ
/// alone below it (`nmin`).
pub const blocking_threshold = 75;

/// `default_relative_cost_estimate_of_shift_chase_to_matmul`.
const rcost = 10;

pub const Error = qz_complex.HgeqzError || ops.Error;

/// Where `ggev` and `gges` take the blocked driver, where it passed the
/// unblocked QZ on the Intel Mac with the whole-block AED window (#962, two
/// pencils a size): Complex64 from 100 (0.79 to 0.87 times its speed at 75,
/// 1.10 to 1.19 at 100, 1.54 to 1.59 at 200), Complex32 from 175 (0.64 to
/// 0.70 at 150, 1.10 to 1.41 at 175, 1.35 to 1.58 at 200).
pub fn routeFrom(comptime T: type) usize {
    return if (T == types.Complex32) 175 else 100;
}

/// The QZ `ggev` and `gges` run: the blocked from `routeFrom`, else the
/// unblocked; `hgeqz`'s arguments.
pub fn hgeqzRouted(al: Allocator, io: Io, comptime T: type, job: SchurJob, compq: SchurVectors, compz: SchurVectors, n: usize, lo: usize, hi: usize, h: []T, ldh: usize, t: []T, ldt: usize, alpha: []T, beta: []T, q: []T, ldq: usize, z: []T, ldz: usize) Error!void {
    if (n < routeFrom(T)) return qz_complex.hgeqzComplex(T, job, compq, compz, n, lo, hi, h, ldh, t, ldt, alpha, beta, q, ldq, z, ldz);
    return hgeqz(al, io, T, job, compq, compz, n, lo, hi, h, ldh, t, ldt, alpha, beta, q, ldq, z, ldz);
}

/// `hgeqzComplex` with the blocked driver from `blocking_threshold`; the
/// same arguments, `lo..hi` with `hi` past the block's end.
pub fn hgeqz(al: Allocator, io: Io, comptime T: type, job: SchurJob, compq: SchurVectors, compz: SchurVectors, n: usize, lo: usize, hi: usize, h: []T, ldh: usize, t: []T, ldt: usize, alpha: []T, beta: []T, q: []T, ldq: usize, z: []T, ldz: usize) Error!void {
    const nmin = @max(15, blocking_threshold);
    if (n < nmin or hi < lo + 2) return qz_complex.hgeqzComplex(T, job, compq, compz, n, lo, hi, h, ldh, t, ldt, alpha, beta, q, ldq, z, ldz);
    const a: Mat(T) = .{ .ptr = h.ptr, .rows = n, .cols = n, .ld = ldh };
    const b: Mat(T) = .{ .ptr = t.ptr, .rows = n, .cols = n, .ld = ldt };
    const qm: ?Mat(T) = if (compq == .none) null else .{ .ptr = q.ptr, .rows = n, .cols = n, .ld = ldq };
    const zm: ?Mat(T) = if (compz == .none) null else .{ .ptr = z.ptr, .rows = n, .cols = n, .ld = ldz };
    if (compq == .from_identity) qm.?.identity();
    if (compz == .from_identity) zm.?.identity();
    try blocked(al, io, T, job == .eigenvalues, lo, hi - 1, a, b, qm, zm, alpha, beta);
    // the unblocked QZ finishes the block, the transformations accumulated
    const acc_q: SchurVectors = if (compq == .none) .none else .accumulate;
    const acc_z: SchurVectors = if (compz == .none) .none else .accumulate;
    return qz_complex.hgeqzComplex(T, job, acc_q, acc_z, n, lo, hi, h, ldh, t, ldt, alpha, beta, q, ldq, z, ldz);
}

/// `hessenberg_to_qz_blocked`'s multishift passes over `ilo..=ihi` (faer's
/// indices), until the block is small or deflated.
fn blocked(al: Allocator, io: Io, comptime T: type, eigvals_only: bool, ilo: usize, ihi: usize, a: Mat(T), b: Mat(T), q: ?Mat(T), z: ?Mat(T), alpha: []T, beta: []T) ops.Error!void {
    const F = Float(T);
    const n = a.rows;
    const ulp = std.math.floatEps(F);
    const safmin = std.math.floatMin(F);
    const smlnum = safmin * (@as(F, @floatFromInt(n)) / ulp);
    const bnorm = auxiliary.normMax(T, b.sub(ilo, ilo, ihi + 1 - ilo, ihi + 1 - ilo));
    const btol = @max(safmin, ulp * bnorm);
    const nmin = @max(15, blocking_threshold);
    const nh = ihi + 1 - ilo;
    const nwr, const nsr, const nbr = sizes(n);
    const nw_max = (n - 3) / 3;
    const maxit = 30 * nh;
    var istart = ilo;
    var istop = ihi;
    var ld: usize = 0;
    var eshift = ops.zero(T);
    // a block below `nmin` goes whole to the AED, `zlaqz0.f`'s workspace
    const wide = @max(nbr, nw_max, nmin);
    const qc = try ops.alloc(T, al, wide, wide);
    defer ops.free(T, al, qc);
    const zc = try ops.alloc(T, al, qc.rows, qc.cols);
    defer ops.free(T, al, zc);
    // the sweeps' and AED's temporaries from one arena, as the Schur form's
    // multishift QR does (#934)
    var arena = scratch_arena.init(&al);
    defer arena.deinit();
    const scratch = arena.allocator();
    for (0..maxit) |_| {
        if (istop == std.math.maxInt(usize) or istart + 1 >= istop) break;
        if (small(T, a, istop, smlnum, ulp)) {
            a.at(istop, istop - 1).* = ops.zero(T);
            istop -= 1;
            ld = 0;
            eshift = ops.zero(T);
        }
        if (small(T, a, istart + 1, smlnum, ulp)) {
            a.at(istart + 1, istart).* = ops.zero(T);
            istart += 1;
            ld = 0;
            eshift = ops.zero(T);
        }
        if (istart + 1 >= istop) break;
        var istart2 = istart;
        var k = istop;
        while (k > istart) : (k -= 1) {
            if (small(T, a, k, smlnum, ulp)) {
                a.at(k, k - 1).* = ops.zero(T);
                istart2 = k;
                break;
            }
        }
        const istartm = if (eigvals_only) istart2 else 0;
        const istopm = if (eigvals_only) istop else n - 1;
        istart2 = chaseInfinite(T, a, b, q, z, istart2, istop, istartm, istopm, btol);
        if (istart2 >= istop) {
            istop = istart2 - 1;
            ld = 0;
            eshift = ops.zero(T);
            continue;
        }
        // a block below `nmin` whole, so the AED deflates all of it, as
        // `zlaqz0.f` (faer caps it at `nw_max` too, which no pass then
        // deflates: #962, #963)
        var nw = @min(nwr, nw_max);
        if (istop + 1 - istart2 < nmin) {
            if (istop + 1 - istart < nmin) {
                nw = istop + 1 - istart;
                istart2 = istart;
            } else nw = istop + 1 - istart2;
        }
        const d = try qz_complex_deflate.deflate(scratch, io, T, eigvals_only, istart2, istop, nw, a, b, q, z, alpha, beta, qc.sub(0, 0, nw, nw), zc.sub(0, 0, nw, nw));
        if (d.nd > 0) {
            istop -%= d.nd;
            ld = 0;
            eshift = ops.zero(T);
        }
        if (100 * d.nd > schur_multishift.nibble_threshold * (d.nd + d.ns) or (istop +% 1) - istart2 < nmin) continue;
        ld += 1;
        var ns = @min(nsr, istop - istart2, d.ns);
        const shiftpos = istop + 1 - d.ns;
        if (ld % 6 == 0) {
            // an exceptional shift
            const maxf: F = @floatFromInt(maxit);
            if (maxf * safmin * ops.abs(T, a.get(istop, istop - 1)) < ops.abs(T, b.get(istop - 1, istop - 1))) {
                eshift = ops.div(T, a.get(istop, istop - 1), b.get(istop - 1, istop - 1));
            } else eshift = ops.add(T, eshift, ops.scalar(T, safmin / maxf));
            alpha[shiftpos] = ops.one(T);
            beta[shiftpos] = eshift;
            ns = 1;
        }
        if (ns == 0) continue;
        const w = @min(nbr, qc.rows);
        try qz_complex_sweep.sweep(scratch, io, T, eigvals_only, istart2, istop, alpha[shiftpos .. shiftpos + ns], beta[shiftpos .. shiftpos + ns], a, b, q, z, qc.sub(0, 0, w, w), zc.sub(0, 0, w, w));
    }
}

/// The deflation window, shift count and sweep window width for `n`,
/// faer's `recommended_deflation_window`, `recommended_shift_count` and
/// `nbr`; the real QZ's blocked driver shares them.
pub fn sizes(n: usize) [3]usize {
    const nsr = schur_multishift.shiftCount(n);
    const fnsr: f64 = @floatFromInt(nsr);
    const itemp0: usize = @intFromFloat(fnsr / @sqrt(1 + 2 * fnsr / ((@as(f64, rcost) / 100) * @as(f64, @floatFromInt(n)))));
    return .{ schur_multishift.deflationWindow(n), nsr, nsr + ((itemp0 -| 1) / 4) * 4 + 4 };
}

/// Zeros on `T`'s diagonal in `istart2..=istop` chased to the block's top
/// and deflated there (faer's infinite eigenvalues); the block's new start.
/// The real QZ's blocked driver shares it, zeroing `T(k2 + 1, k2)` after
/// each row rotation as faer's real form does.
pub fn chaseInfinite(comptime T: type, a: Mat(T), b: Mat(T), q: ?Mat(T), z: ?Mat(T), istart: usize, istop: usize, istartm: usize, istopm: usize, btol: Float(T)) usize {
    const n = a.rows;
    var istart2 = istart;
    var k = istop + 1;
    while (k > istart2) {
        k -= 1;
        if (ops.abs(T, b.get(k, k)) >= btol) continue;
        var k2 = k;
        while (k2 > istart2) : (k2 -= 1) {
            const g = givens(T, b.get(k2 - 1, k2), b.get(k2 - 1, k2 - 1));
            b.at(k2 - 1, k2).* = g.r;
            b.at(k2 - 1, k2 - 1).* = ops.zero(T);
            for (istartm..k2 - 1) |i| rotPair(T, g.c, g.s, b.at(i, k2), b.at(i, k2 - 1));
            for (istartm..@min(istop, k2 + 1) + 1) |i| rotPair(T, g.c, g.s, a.at(i, k2), a.at(i, k2 - 1));
            if (z) |zz| for (0..n) |i| rotPair(T, g.c, g.s, zz.at(i, k2), zz.at(i, k2 - 1));
            if (k2 < istop) {
                const g2 = givens(T, a.get(k2, k2 - 1), a.get(k2 + 1, k2 - 1));
                a.at(k2, k2 - 1).* = g2.r;
                a.at(k2 + 1, k2 - 1).* = ops.zero(T);
                for (k2..istopm + 1) |j| rotPair(T, g2.c, g2.s, a.at(k2, j), a.at(k2 + 1, j));
                for (k2..istopm + 1) |j| rotPair(T, g2.c, g2.s, b.at(k2, j), b.at(k2 + 1, j));
                if (comptime !isComplex(T)) b.at(k2 + 1, k2).* = 0;
                if (q) |qq| for (0..n) |i| rotPair(T, g2.c, conj(T, g2.s), qq.at(i, k2), qq.at(i, k2 + 1));
            }
        }
        if (istart2 < istop) {
            const g = givens(T, a.get(istart2, istart2), a.get(istart2 + 1, istart2));
            a.at(istart2, istart2).* = g.r;
            a.at(istart2 + 1, istart2).* = ops.zero(T);
            for (istart2 + 1..istopm + 1) |j| rotPair(T, g.c, g.s, a.at(istart2, j), a.at(istart2 + 1, j));
            for (istart2 + 1..istopm + 1) |j| rotPair(T, g.c, g.s, b.at(istart2, j), b.at(istart2 + 1, j));
            if (q) |qq| for (0..n) |i| rotPair(T, g.c, conj(T, g.s), qq.at(i, istart2), qq.at(i, istart2 + 1));
        }
        istart2 += 1;
    }
    return istart2;
}

/// Whether `a(k, k - 1)` is negligible against its neighbors on the
/// diagonal, faer's (`zlaqz0.f`'s) test.
pub fn small(comptime T: type, a: Mat(T), k: usize, smlnum: Float(T), ulp: Float(T)) bool {
    return ops.abs(T, a.get(k, k - 1)) <= @max(smlnum, ulp * (ops.abs(T, a.get(k, k)) + ops.abs(T, a.get(k - 1, k - 1))));
}
