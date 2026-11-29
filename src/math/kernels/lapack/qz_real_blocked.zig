//! The real QZ's blocked driver from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/gevd/qz_real/mod.rs`'s `hessenberg_to_qz_blocked`
//! (LAPACK's `dlaqz0`) with `GeneralizedSchurParams`' defaults: each pass
//! deflates the block's ends (a 2 x 2 block at once) and chases zeros off
//! `T`'s diagonal, then an aggressive early deflation (`qz_real_deflate.zig`)
//! and, unless it deflated enough, a multishift sweep (`qz_real_sweep.zig`);
//! the unblocked QZ (`qz_real.zig`) finishes the block, and runs it alone
//! below `blocking_threshold`. The parameters, end tests and zero chase are
//! the complex driver's (`qz_complex_blocked.zig`).

const std = @import("std");
const auxiliary = @import("auxiliary.zig");
const ops = @import("ops.zig");
const scratch_arena = @import("scratch_arena.zig");
const qz_real = @import("qz_real.zig");
const qz_real_sweep = @import("qz_real_sweep.zig");
const qz_real_deflate = @import("qz_real_deflate.zig");
const qz_complex_blocked = @import("qz_complex_blocked.zig");
const schur_multishift = @import("schur_multishift.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const SchurJob = qz_real.SchurJob;
const SchurVectors = qz_real.SchurVectors;
const small = qz_complex_blocked.small;

pub const blocking_threshold = qz_complex_blocked.blocking_threshold;
pub const Error = qz_complex_blocked.Error;

/// Where `ggev` and `gges` take the blocked driver, where it passed the
/// unblocked QZ on the Intel Mac (#942, two pencils a size): f64 from 150
/// (0.82 to 0.90 times its speed at 125, 1.07 to 1.26 at 150, 1.39 to
/// 1.63 at 200), f32 from 300 (0.72 to 1.09 at 200, 1.02 to 1.07 at 250,
/// 1.33 to 1.37 at 300).
pub fn routeFrom(comptime F: type) usize {
    return if (F == f32) 300 else 150;
}

/// The QZ `ggev` and `gges` run: the blocked from `routeFrom`, else the
/// unblocked; `hgeqzReal`'s arguments.
pub fn hgeqzRouted(al: Allocator, io: Io, comptime F: type, job: SchurJob, compq: SchurVectors, compz: SchurVectors, n: usize, lo: usize, hi: usize, h: []F, ldh: usize, t: []F, ldt: usize, alphar: []F, alphai: []F, beta: []F, q: []F, ldq: usize, z: []F, ldz: usize) Error!void {
    if (n < routeFrom(F)) return qz_real.hgeqzReal(io, F, job, compq, compz, n, lo, hi, h, ldh, t, ldt, alphar, alphai, beta, q, ldq, z, ldz);
    return hgeqz(al, io, F, job, compq, compz, n, lo, hi, h, ldh, t, ldt, alphar, alphai, beta, q, ldq, z, ldz);
}

/// `hgeqzReal` with the blocked driver from `blocking_threshold`; the same
/// arguments, `lo..hi` with `hi` past the block's end.
pub fn hgeqz(al: Allocator, io: Io, comptime F: type, job: SchurJob, compq: SchurVectors, compz: SchurVectors, n: usize, lo: usize, hi: usize, h: []F, ldh: usize, t: []F, ldt: usize, alphar: []F, alphai: []F, beta: []F, q: []F, ldq: usize, z: []F, ldz: usize) Error!void {
    const nmin = @max(15, blocking_threshold);
    if (n < nmin or hi < lo + 2) return qz_real.hgeqzReal(io, F, job, compq, compz, n, lo, hi, h, ldh, t, ldt, alphar, alphai, beta, q, ldq, z, ldz);
    const a: Mat(F) = .{ .ptr = h.ptr, .rows = n, .cols = n, .ld = ldh };
    const b: Mat(F) = .{ .ptr = t.ptr, .rows = n, .cols = n, .ld = ldt };
    const qm: ?Mat(F) = if (compq == .none) null else .{ .ptr = q.ptr, .rows = n, .cols = n, .ld = ldq };
    const zm: ?Mat(F) = if (compz == .none) null else .{ .ptr = z.ptr, .rows = n, .cols = n, .ld = ldz };
    if (compq == .from_identity) qm.?.identity();
    if (compz == .from_identity) zm.?.identity();
    try blocked(al, io, F, job == .eigenvalues, lo, hi - 1, a, b, qm, zm, alphar, alphai, beta);
    // the unblocked QZ finishes the block, the transformations accumulated
    const acc_q: SchurVectors = if (compq == .none) .none else .accumulate;
    const acc_z: SchurVectors = if (compz == .none) .none else .accumulate;
    return qz_real.hgeqzReal(io, F, job, acc_q, acc_z, n, lo, hi, h, ldh, t, ldt, alphar, alphai, beta, q, ldq, z, ldz);
}

/// `hessenberg_to_qz_blocked`'s multishift passes over `ilo..=ihi` (faer's
/// indices), until the block is small or deflated.
fn blocked(al: Allocator, io: Io, comptime F: type, eigvals_only: bool, ilo: usize, ihi: usize, a: Mat(F), b: Mat(F), q: ?Mat(F), z: ?Mat(F), alphar: []F, alphai: []F, beta: []F) ops.Error!void {
    const n = a.rows;
    const ulp = std.math.floatEps(F);
    const safmin = std.math.floatMin(F);
    const smlnum = safmin * (@as(F, @floatFromInt(n)) / ulp);
    const bnorm = auxiliary.normMax(F, b.sub(ilo, ilo, ihi + 1 - ilo, ihi + 1 - ilo));
    const btol = @max(safmin, ulp * bnorm);
    const nmin = @max(15, blocking_threshold);
    const nh = ihi + 1 - ilo;
    const nwr, const nsr, const nbr = qz_complex_blocked.sizes(n);
    const nw_max = (n - 3) / 3 + ((n - 3) / 3) % 2;
    const maxit = 30 * nh;
    var istart = ilo;
    var istop = ihi;
    var ld: usize = 0;
    var eshift: F = 0;
    // a block below `nmin` goes whole to the AED, `dlaqz0.f`'s workspace
    const wide = @max(nbr, nw_max, nmin);
    const qc = try ops.alloc(F, al, wide, wide);
    defer ops.free(F, al, qc);
    const zc = try ops.alloc(F, al, qc.rows, qc.cols);
    defer ops.free(F, al, zc);
    // the sweeps' and AED's temporaries from one arena, as the complex QZ's
    var arena = scratch_arena.init(&al);
    defer arena.deinit();
    const scratch = arena.allocator();
    for (0..maxit) |_| {
        if (istop == std.math.maxInt(usize) or istart + 1 >= istop) break;
        // the ends, a 2 x 2 block first; the bottom one zeroed as
        // `dlaqz0.f`'s, where faer leaves it
        if (small(F, a, istop - 1, smlnum, ulp)) {
            a.at(istop - 1, istop - 2).* = 0;
            istop -= 2;
            ld = 0;
            eshift = 0;
        } else if (small(F, a, istop, smlnum, ulp)) {
            a.at(istop, istop - 1).* = 0;
            istop -= 1;
            ld = 0;
            eshift = 0;
        }
        if (small(F, a, istart + 2, smlnum, ulp)) {
            a.at(istart + 2, istart + 1).* = 0;
            istart += 2;
            ld = 0;
            eshift = 0;
        } else if (small(F, a, istart + 1, smlnum, ulp)) {
            a.at(istart + 1, istart).* = 0;
            istart += 1;
            ld = 0;
            eshift = 0;
        }
        if (istart + 1 >= istop) break;
        var istart2 = istart;
        var k = istop;
        while (k > istart) : (k -= 1) {
            if (small(F, a, k, smlnum, ulp)) {
                a.at(k, k - 1).* = 0;
                istart2 = k;
                break;
            }
        }
        const istartm = if (eigvals_only) istart2 else 0;
        const istopm = if (eigvals_only) istop else n - 1;
        istart2 = qz_complex_blocked.chaseInfinite(F, a, b, q, z, istart2, istop, istartm, istopm, btol);
        if (istart2 >= istop) {
            istop = istart2 - 1;
            ld = 0;
            eshift = 0;
            continue;
        }
        // a block below `nmin` whole, so the AED deflates all of it, as
        // `dlaqz0.f` (faer caps it at `nw_max` too, leaving blocks of
        // `nw_max` to `nmin` rows that no pass deflates: 0.0014 times the
        // unblocked QZ's speed at n = 75 on the Intel Mac, #942, #963)
        var nw = @min(nwr, nw_max);
        if (istop + 1 - istart2 < nmin) {
            if (istop + 1 - istart < nmin) {
                nw = istop + 1 - istart;
                istart2 = istart;
            } else nw = istop + 1 - istart2;
        }
        const d = try qz_real_deflate.deflate(scratch, io, F, eigvals_only, istart2, istop, nw, a, b, q, z, alphar, alphai, beta, qc.sub(0, 0, nw, nw), zc.sub(0, 0, nw, nw));
        if (d.nd > 0) {
            istop -%= d.nd;
            ld = 0;
            eshift = 0;
        }
        if (100 * d.nd > schur_multishift.nibble_threshold * (d.nd + d.ns) or (istop +% 1) - istart2 < nmin) continue;
        ld += 1;
        var ns = @min(nsr, istop - istart2, d.ns);
        const shiftpos = istop + 1 - d.ns;
        // each pair's conjugates together
        var i = shiftpos;
        while (i + 1 < istop) : (i += 2) {
            if (alphai[i] != -alphai[i + 1]) for ([_][]F{ alphar, alphai, beta }) |v| {
                const tmp = v[i];
                v[i] = v[i + 1];
                v[i + 1] = v[i + 2];
                v[i + 2] = tmp;
            };
        }
        if (ld % 6 == 0) {
            // an exceptional shift, a real pair
            const maxf: F = @floatFromInt(maxit);
            if (maxf * safmin * @abs(a.get(istop, istop - 1)) < @abs(b.get(istop - 1, istop - 1))) {
                eshift = a.get(istop, istop - 1) / b.get(istop - 1, istop - 1);
            } else eshift += 1 / (safmin * maxf);
            alphar[shiftpos] = 1;
            alphar[shiftpos + 1] = 0;
            alphai[shiftpos] = 0;
            alphai[shiftpos + 1] = 0;
            beta[shiftpos] = eshift;
            beta[shiftpos + 1] = eshift;
            ns = 2;
        }
        if (ns == 0) continue;
        const w = @min(nbr, qc.rows);
        try qz_real_sweep.sweep(scratch, io, F, eigvals_only, istart2, istop, alphar[shiftpos .. shiftpos + ns], alphai[shiftpos .. shiftpos + ns], beta[shiftpos .. shiftpos + ns], a, b, q, z, qc.sub(0, 0, w, w), zc.sub(0, 0, w, w));
    }
}
