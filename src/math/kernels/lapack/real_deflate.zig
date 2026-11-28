//! Real aggressive early deflation from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/evd/schur/real_schur.rs`'s `aggressive_early_deflation`
//! (LAPACK's `xLAQR3`). The trailing `nw` window of the active block goes to
//! its Schur form; eigenvalues whose spike entry is negligible deflate, the
//! rest are sorted (largest first, as `dlaqr3.f`) to serve as the next
//! sweep's shifts, and the window is reduced to Hessenberg form again. Its
//! `V`, `T`, `WH` and `WV` live in `A`'s strictly lower part, as the
//! sweep's (`schur_sweep.zig`).
//! Faer's `schur_move` is `dtrexc.f`, here `trexc.moveReal`.

const std = @import("std");
const ops = @import("ops.zig");
const hh = @import("householder.zig");
const hessenberg = @import("hessenberg.zig");
const real_schur = @import("real_schur.zig");
const schur_sweep = @import("schur_sweep.zig");
const trexc_move = @import("trexc.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;

/// The undeflated eigenvalues left as shifts (`ns`) and the deflated (`nd`).
pub const Deflation = struct { ns: usize, nd: usize };

/// The deflation of `a`'s window `ihi - nw..ihi` of the Hessenberg block
/// `ilo..ihi` (at most `(n - 3) / 3`), its eigenvalues into `s_re`, `s_im`
/// at its rows: the deflated last, the shifts before them. `want_t` and `z`
/// as the sweep's. `n` at least 12.
pub fn deflate(al: Allocator, io: Io, comptime F: type, want_t: bool, a: Mat(F), z: ?Mat(F), s_re: []F, s_im: []F, ilo: usize, ihi: usize, nw: usize) Error!Deflation {
    const n = a.rows;
    const eps = std.math.floatEps(F);
    const small_num = std.math.floatMin(F) / eps * @as(F, @floatFromInt(n));
    const nw_max = (n - 3) / 3;
    const jw = @min(nw, ihi - ilo, nw_max);
    const kwtop = ihi - jw;
    var s_spike: F = if (kwtop == ilo) 0 else a.get(kwtop, kwtop - 1);
    if (kwtop + 1 == ihi) {
        s_re[kwtop] = a.get(kwtop, kwtop);
        s_im[kwtop] = 0;
        if (@abs(s_spike) <= @max(eps * @abs(a.get(kwtop, kwtop)), small_num)) {
            if (kwtop > ilo) a.at(kwtop, kwtop - 1).* = 0;
            return .{ .ns = 0, .nd = 1 };
        }
        return .{ .ns = 1, .nd = 0 };
    }
    const v = a.sub(n - jw, 0, jw, jw);
    const tw = a.sub(n - jw, jw, jw, jw);
    const wh = a.sub(n - jw, jw, jw, n - 2 * jw - 3);
    const wv = a.sub(jw + 3, 0, n - 2 * jw - 3, jw);
    // the window, Hessenberg, into `T`
    tw.fill(0);
    for (0..jw) |j| for (0..@min(j + 2, jw)) |i| {
        tw.at(i, j).* = a.get(kwtop + i, kwtop + j);
    };
    v.identity();
    const infqr = real_schur.lahqr(io, F, true, tw, v, s_re[kwtop..ihi], s_im[kwtop..ihi], 0, jw);
    // the deflation test, bottom up, each undeflatable block moved up
    var ns = jw;
    var ilst = infqr;
    while (ilst < ns) {
        if (ns > 1 and tw.get(ns - 1, ns - 2) != 0) {
            var t = @abs(tw.get(ns - 1, ns - 1)) + @sqrt(@abs(tw.get(ns - 1, ns - 2))) * @sqrt(@abs(tw.get(ns - 2, ns - 1)));
            if (t == 0) t = @abs(s_spike);
            if (@max(@abs(s_spike * v.get(0, ns - 1)), @abs(s_spike * v.get(0, ns - 2))) <= @max(eps * t, small_num)) {
                ns -= 2;
            } else {
                try move(io, F, tw, v, ns - 2, &ilst);
                ilst += 2;
            }
        } else {
            var t = @abs(tw.get(ns - 1, ns - 1));
            if (t == 0) t = @abs(s_spike);
            if (@abs(s_spike) * @abs(v.get(0, ns - 1)) <= @max(eps * t, small_num)) {
                ns -= 1;
            } else {
                try move(io, F, tw, v, ns - 1, &ilst);
                ilst += 1;
            }
        }
    }
    if (ns == 0) s_spike = 0;
    if (ns == jw) return .{ .ns = ns - infqr, .nd = 0 };
    try sortShifts(io, F, tw, v, infqr, ns);
    // the window's eigenvalues, in their new order
    var i: usize = 0;
    while (i < jw) {
        if (i + 1 < jw and tw.get(i + 1, i) != 0) {
            const e = real_schur.eig22(F, tw.get(i, i), tw.get(i, i + 1), tw.get(i + 1, i), tw.get(i + 1, i + 1));
            s_re[kwtop + i] = e[0][0];
            s_im[kwtop + i] = e[0][1];
            s_re[kwtop + i + 1] = e[1][0];
            s_im[kwtop + i + 1] = e[1][1];
            i += 2;
        } else {
            s_re[kwtop + i] = tw.get(i, i);
            s_im[kwtop + i] = 0;
            i += 1;
        }
    }
    if (s_spike != 0) try respike(al, io, F, tw, v, wv.col(0), ns, jw);
    if (kwtop > 0) a.at(kwtop, kwtop - 1).* = s_spike * v.get(0, 0);
    for (0..jw) |j| for (0..@min(j + 2, jw)) |r| {
        a.at(kwtop + r, kwtop + j).* = tw.get(r, j);
    };
    try schur_sweep.applyWindow(al, io, F, want_t, a, z, ilo, ihi, v, kwtop, wh, wv);
    return .{ .ns = ns - infqr, .nd = jw - ns };
}

/// `schur_move` (`dtrexc.f`): the block at `ifst` of `tw` to `ilst`, which
/// ends at the moved block's first row; a rejected swap leaves it where it
/// stopped.
fn move(io: Io, comptime F: type, tw: Mat(F), v: Mat(F), ifst: usize, ilst: *usize) Error!void {
    var f = ifst + 1;
    var l = ilst.* + 1;
    _ = try trexc_move.moveReal(io, F, tw.rows, tw.ptr, tw.ld, v.ptr, v.ld, &f, &l);
    ilst.* = l - 1;
}

/// The undeflated blocks `infqr..ns` of `tw` bubble-sorted by `|λ|`
/// (2 x 2 blocks by `|t_ii| + √|t_i+1,i| √|t_i,i+1|`), largest first, as
/// `dlaqr3.f` does (faer's sorts the deflated rows `ns..jw` instead); a
/// rejected move leaves its block. 1-based indices, as the reference's.
fn sortShifts(io: Io, comptime F: type, tw: Mat(F), v: Mat(F), infqr: usize, ns: usize) Error!void {
    const jw = tw.rows;
    const t = struct {
        fn at(m: Mat(F), i: usize, j: usize) F {
            return m.get(i - 1, j - 1);
        }
    }.at;
    var sorted = false;
    var i = ns + 1;
    while (!sorted) {
        sorted = true;
        const kend = i - 1;
        i = infqr + 1;
        var k = if (i == ns or t(tw, i + 1, i) == 0) i + 1 else i + 2;
        while (k <= kend) {
            const evi = if (k == i + 1) @abs(t(tw, i, i)) else @abs(t(tw, i, i)) + @sqrt(@abs(t(tw, i + 1, i))) * @sqrt(@abs(t(tw, i, i + 1)));
            const evk = if (k == kend or t(tw, k + 1, k) == 0) @abs(t(tw, k, k)) else @abs(t(tw, k, k)) + @sqrt(@abs(t(tw, k + 1, k))) * @sqrt(@abs(t(tw, k, k + 1)));
            if (evi >= evk) {
                i = k;
            } else {
                sorted = false;
                var ifst = i;
                var ilst = k;
                const ok = try trexc_move.moveReal(io, F, jw, tw.ptr, tw.ld, v.ptr, v.ld, &ifst, &ilst);
                i = if (ok) ilst else k;
            }
            k = if (i == kend or t(tw, i + 1, i) == 0) i + 1 else i + 2;
        }
    }
}

/// The spike's first `ns` entries reflected to one, the reflection applied
/// to `tw` from both sides and to `v`'s columns, then `tw`'s leading `ns`
/// square reduced to Hessenberg form again, its reflections applied to the
/// rest of `tw` and to `v`. `vv` (`ns`) is workspace.
fn respike(al: Allocator, io: Io, comptime F: type, tw: Mat(F), v: Mat(F), vv: [*]F, ns: usize, jw: usize) Error!void {
    for (0..ns) |i| vv[i] = v.get(0, i);
    var beta = vv[0];
    const info = hh.make(io, F, &beta, ns - 1, vv + 1, 1, null, 0);
    vv[0] = 1;
    const tau = 1 / info.tau;
    const tmp = try al.alloc(F, jw);
    defer al.free(tmp);
    // `tw[0..ns, :] -= tau vv (vvᵀ tw)`
    for (0..jw) |j| {
        var s: F = 0;
        for (0..ns) |r| s += vv[r] * tw.get(r, j);
        tmp[j] = s;
    }
    for (0..jw) |j| for (0..ns) |r| {
        tw.at(r, j).* += -tau * vv[r] * tmp[j];
    };
    // `tw[:, 0..ns]` and `v[:, 0..ns]` `-= tau (m vv) vvᵀ`
    for ([_]Mat(F){ tw, v }) |m| {
        for (0..jw) |r| {
            var s: F = 0;
            for (0..ns) |c| s += m.get(r, c) * vv[c];
            tmp[r] = s;
        }
        for (0..ns) |c| for (0..jw) |r| {
            m.at(r, c).* += -tau * tmp[r] * vv[c];
        };
    }
    vv[0] = beta;
    if (ns < 2) return;
    const factor = try ops.alloc(F, al, 1, ns - 1);
    defer ops.free(F, al, factor);
    try hessenberg.hessenberg(al, io, F, tw.sub(0, 0, ns, ns), factor);
    const basis = tw.sub(1, 0, ns - 1, ns - 1);
    try hh.applySequenceTransposed(al, io, F, basis, factor, true, tw.sub(1, ns, ns - 1, jw - ns));
    try hh.applySequenceRight(al, io, F, basis, factor, false, false, v.sub(0, 1, jw, ns - 1));
}
