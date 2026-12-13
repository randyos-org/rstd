//! Real QZ aggressive early deflation from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/gevd/qz_real/mod.rs`'s `aggressive_early_deflation`
//! (LAPACK's `dlaqz3`). The trailing `nw` window of the active block goes to
//! real generalized Schur form, here by the unblocked QZ (`hgeqzReal`, as
//! the complex one's); blocks whose spike entries are negligible deflate,
//! the rest move up; the spike is reduced back to one entry and the window
//! to Hessenberg-triangular form by `qz_real_sweep.zig`'s bulge chase, the
//! rest of the pencil updated by `gemm`. Faer's `swap_qz` and `reorder_qz`
//! are here `tgexc.moveReal` (`dtgexc.f` over `dtgex2.f`), the same moves.

const std = @import("std");
const ops = @import("ops.zig");
const qz_real = @import("qz_real.zig");
const qz_real_sweep = @import("qz_real_sweep.zig");
const qz_complex_sweep = @import("qz_complex_sweep.zig");
const qz_2x2 = @import("qz_2x2.zig");
const gghrd_reduce = @import("gghrd.zig");
const tgexc_move = @import("tgexc.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;
const givens = gghrd_reduce.givens;
const rows = qz_real_sweep.rows;
const cols = qz_real_sweep.cols;

/// The undeflated eigenvalues left as shifts (`ns`) and the deflated (`nd`).
pub const Deflation = struct { ns: usize, nd: usize };

/// The deflation of the window `ihi + 1 - nw..=ihi` of the
/// Hessenberg-triangular block `ilo..=ihi` of `(a, b)` (faer's indices,
/// `ihi` inclusive), its eigenvalues into `alphar`, `alphai`, `beta` at its
/// rows; `eigvals_only`, `q` and `z` as the sweep's; `qc`, `zc` square
/// workspace at least `nw` wide.
pub fn deflate(al: Allocator, io: Io, comptime F: type, eigvals_only: bool, ilo: usize, ihi: usize, nw: usize, a: Mat(F), b: Mat(F), q: ?Mat(F), z: ?Mat(F), alphar: []F, alphai: []F, beta: []F, qc_all: Mat(F), zc_all: Mat(F)) Error!Deflation {
    const n = a.rows;
    const ulp = std.math.floatEps(F);
    const safmin = std.math.floatMin(F);
    const smlnum = safmin * (@as(F, @floatFromInt(n)) / ulp);
    const jw = @min(nw, ihi + 1 - ilo);
    const kwtop = ihi + 1 - jw;
    const s: F = if (kwtop == ilo) 0 else a.get(kwtop, kwtop - 1);
    if (ihi == kwtop and @abs(s) <= @max(smlnum, @abs(a.get(kwtop, kwtop)) * ulp) and kwtop > ilo) a.at(kwtop, kwtop - 1).* = 0;
    const qc = qc_all.sub(0, 0, jw, jw);
    const zc = zc_all.sub(0, 0, jw, jw);
    qc.identity();
    zc.identity();
    const aw = a.sub(kwtop, kwtop, jw, jw);
    const bw = b.sub(kwtop, kwtop, jw, jw);
    // the window's generalized Schur form; a window the QZ leaves unfinished
    // keeps what it reached, as faer's (which has no failure)
    qz_real.hgeqzReal(io, F, .schur_form, .accumulate, .accumulate, jw, 0, jw, aw.slice(), aw.ld, bw.slice(), bw.ld, alphar[kwtop .. kwtop + jw], alphai[kwtop .. kwtop + jw], beta[kwtop .. kwtop + jw], qc.slice(), qc.ld, zc.slice(), zc.ld) catch |e| switch (e) {
        error.NoConvergence => {},
        // the window is in range and its slices sized here
        error.BlockOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
    };
    // the deflation test, bottom up, each undeflatable block moved up;
    // `kwbot` the last undeflated row, `kwtop - 1` (wrapping) when none is
    var kwbot: usize = kwtop -% 1;
    if (kwtop != ilo and s != 0) {
        kwbot = ihi;
        const p: tgexc_move.Pencil(F) = .{ .n = jw, .a = aw.ptr, .lda = aw.ld, .b = bw.ptr, .ldb = bw.ld, .q = qc.ptr, .ldq = qc.ld, .z = zc.ptr, .ldz = zc.ld };
        var k: usize = 0;
        var k2: usize = 0;
        while (k < jw) {
            const pair = kwbot + 1 >= kwtop + 2 and a.get(kwbot, kwbot - 1) != 0;
            var temp = @abs(a.get(kwbot, kwbot));
            if (pair) temp += @sqrt(@abs(a.get(kwbot, kwbot - 1))) * @sqrt(@abs(a.get(kwbot - 1, kwbot)));
            if (temp == 0) temp = @abs(s);
            const spike = @abs(s * qc.get(0, kwbot - kwtop));
            const negligible = if (pair)
                @max(@abs(s * qc.get(0, kwbot - kwtop - 1)), spike) <= @max(smlnum, ulp * temp)
            else
                spike < @max(smlnum, ulp * temp);
            const size: usize = if (pair) 2 else 1;
            if (negligible) {
                kwbot -= size;
            } else {
                // `reorder_qz`, 1-based as `dtgexc`; a rejected swap leaves
                // the block where it stopped, as `dlaqz3`'s
                var ifst = kwbot - kwtop + 1;
                var ilst = k2 + 1;
                _ = try tgexc_move.moveReal(al, io, F, p, &ifst, &ilst);
                k2 += size;
            }
            k += size;
        }
    }
    const nd = ihi -% kwbot;
    const ns = jw - nd;
    var k = kwtop;
    while (k <= ihi) {
        if (k < ihi and a.get(k + 1, k) != 0) {
            const e = qz_2x2.eig2x2(F, .{ a.get(k, k), a.get(k, k + 1), a.get(k + 1, k), a.get(k + 1, k + 1) }, .{ b.get(k, k), b.get(k, k + 1), b.get(k + 1, k), b.get(k + 1, k + 1) });
            beta[k] = e.scale1;
            beta[k + 1] = e.scale2;
            alphar[k] = e.wr1;
            alphar[k + 1] = e.wr2;
            alphai[k] = e.wi;
            alphai[k + 1] = -e.wi;
            k += 2;
        } else {
            alphar[k] = a.get(k, k);
            alphai[k] = 0;
            beta[k] = b.get(k, k);
            k += 1;
        }
    }
    if (kwtop != ilo and s != 0 and ns > 0) respike(F, a, b, qc, zc, ihi, kwtop, kwbot, jw);
    // the rest of the pencil: `QCᵀ` right of the window, `ZC` above it
    const istartm = if (eigvals_only) ilo else 0;
    const istopm = if (eigvals_only) ihi else n - 1;
    try qz_complex_sweep.window(al, io, F, a, b, q, z, qc, zc, kwtop, ihi + 1, kwtop, kwtop, istartm, istopm);
    return .{ .ns = ns, .nd = nd };
}

/// The spike `s QC[0, :]` into column `kwtop - 1` for the undeflated rows
/// `kwtop..=kwbot`, reduced to its first entry by rotations from the bottom,
/// then the window back to Hessenberg-triangular form: 2 x 2 bulges by
/// `chase_bulge_2x2`, single poles by rotations.
fn respike(comptime F: type, a: Mat(F), b: Mat(F), qc: Mat(F), zc: Mat(F), ihi: usize, kwtop: usize, kwbot: usize, jw: usize) void {
    const scale = a.get(kwtop, kwtop - 1);
    for (kwtop..kwbot + 1) |i| a.at(i, kwtop - 1).* = qc.get(0, i - kwtop) * scale;
    var k = kwbot;
    while (k > kwtop) {
        k -= 1;
        const g = givens(F, a.get(k, kwtop - 1), a.get(k + 1, kwtop - 1));
        a.at(k, kwtop - 1).* = g.r;
        a.at(k + 1, kwtop - 1).* = 0;
        rows(F, a, g.c, g.s, k, k + 1, @max(kwtop, k - 1), ihi + 1);
        rows(F, b, g.c, g.s, k, k + 1, k - 1, ihi + 1);
        cols(F, qc, g.c, g.s, k - kwtop, k + 1 - kwtop, 0, qc.rows);
    }
    const istartm = kwtop;
    const istopm = ihi;
    k = kwbot;
    while (k > kwtop) {
        k -= 1;
        if (k >= kwtop + 1 and a.get(k + 1, k - 1) != 0) {
            // a double pole down and out
            for (k - 1..kwbot - 1) |k2| qz_real_sweep.chase(F, k2, kwtop, kwtop + jw - 1, kwbot, a, b, kwtop, qc, kwtop, zc);
            k -= 1;
            continue;
        }
        // a single pole down and out
        for (k..kwbot - 1) |k2| {
            const g1 = givens(F, b.get(k2 + 1, k2 + 1), b.get(k2 + 1, k2));
            b.at(k2 + 1, k2 + 1).* = g1.r;
            b.at(k2 + 1, k2).* = 0;
            cols(F, a, g1.c, g1.s, k2 + 1, k2, istartm, k2 + 3);
            cols(F, b, g1.c, g1.s, k2 + 1, k2, istartm, k2 + 1);
            cols(F, zc, g1.c, g1.s, k2 + 1 - kwtop, k2 - kwtop, 0, zc.rows);
            const g2 = givens(F, a.get(k2 + 1, k2), a.get(k2 + 2, k2));
            a.at(k2 + 1, k2).* = g2.r;
            a.at(k2 + 2, k2).* = 0;
            rows(F, a, g2.c, g2.s, k2 + 1, k2 + 2, k2 + 1, istopm + 1);
            rows(F, b, g2.c, g2.s, k2 + 1, k2 + 2, k2 + 1, istopm + 1);
            cols(F, qc, g2.c, g2.s, k2 + 1 - kwtop, k2 + 2 - kwtop, 0, qc.rows);
        }
        const g = givens(F, b.get(kwbot, kwbot), b.get(kwbot, kwbot - 1));
        b.at(kwbot, kwbot).* = g.r;
        b.at(kwbot, kwbot - 1).* = 0;
        cols(F, b, g.c, g.s, kwbot, kwbot - 1, istartm, kwbot);
        cols(F, a, g.c, g.s, kwbot, kwbot - 1, istartm, kwbot + 1);
        cols(F, zc, g.c, g.s, kwbot - kwtop, kwbot - 1 - kwtop, 0, zc.rows);
    }
}
