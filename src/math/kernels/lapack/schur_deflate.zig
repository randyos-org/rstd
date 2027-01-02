//! Aggressive early deflation from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `aggressive_early_deflation` of `faer/src/linalg/evd/schur/`'s
//! `real_schur.rs` and `complex_schur.rs` (LAPACK's `xLAQR3`), one generic
//! form. The trailing `nw` window of the active block goes to its Schur form
//! (`lahqr`, or for complex windows from 75 the multishift QR, as faer's);
//! eigenvalues whose spike entry is negligible deflate, the rest are sorted
//! (largest first, as `dlaqr3.f` and `zlaqr3.f`) to serve as the next
//! sweep's shifts, and the window is reduced to Hessenberg form again.
//! Its `V`, `T`, `WH` and `WV` live in `A`'s strictly lower part, as the
//! sweep's (`schur_sweep.zig`). Faer's `schur_move` is `dtrexc.f` and
//! `ztrexc.f`, here `trexc.moveReal` and `moveComplex`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const hh = @import("householder.zig");
const hessenberg = @import("hessenberg.zig");
const real_schur = @import("real_schur.zig");
const complex_schur = @import("complex_schur.zig");
const schur_sweep = @import("schur_sweep.zig");
const schur_multishift = @import("schur_multishift.zig");
const trexc_move = @import("trexc.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Mat = ops.Mat;
const Error = ops.Error;
const abs1 = ops.abs1;
const conj = ops.conj;
const mul = ops.mul;

/// The undeflated eigenvalues left as shifts (`ns`) and the deflated (`nd`).
pub const Deflation = struct { ns: usize, nd: usize };

/// Where the eigenvalues go: real `re` and `im`, complex `λ`s.
pub fn Values(comptime T: type) type {
    return if (isComplex(T)) []T else struct { re: []Float(T), im: []Float(T) };
}

/// The deflation of `a`'s window `ihi - nw..ihi` of the Hessenberg block
/// `ilo..ihi` (at most `(n - 3) / 3`), its eigenvalues into `s` at its rows:
/// the deflated last, the shifts before them. `want_t` and `z` as the
/// sweep's. `n` at least 12.
pub fn deflate(al: Allocator, io: Io, comptime T: type, want_t: bool, a: Mat(T), z: ?Mat(T), s: Values(T), ilo: usize, ihi: usize, nw: usize) Error!Deflation {
    const F = Float(T);
    const n = a.rows;
    const eps = std.math.floatEps(F);
    const small_num = std.math.floatMin(F) / eps * @as(F, @floatFromInt(n));
    const nw_max = (n - 3) / 3;
    const jw = @min(nw, ihi - ilo, nw_max);
    const kwtop = ihi - jw;
    var s_spike: T = if (kwtop == ilo) ops.zero(T) else a.get(kwtop, kwtop - 1);
    if (kwtop + 1 == ihi) {
        setValue(T, s, kwtop, a.get(kwtop, kwtop));
        if (abs1(T, s_spike) <= @max(eps * abs1(T, a.get(kwtop, kwtop)), small_num)) {
            if (kwtop > ilo) a.at(kwtop, kwtop - 1).* = ops.zero(T);
            return .{ .ns = 0, .nd = 1 };
        }
        return .{ .ns = 1, .nd = 0 };
    }
    const v = a.sub(n - jw, 0, jw, jw);
    const tw = a.sub(n - jw, jw, jw, jw);
    const wh = a.sub(n - jw, jw, jw, n - 2 * jw - 3);
    const wv = a.sub(jw + 3, 0, n - 2 * jw - 3, jw);
    // the window, Hessenberg, into `T`
    tw.fill(ops.zero(T));
    for (0..jw) |j| for (0..@min(j + 2, jw)) |i| {
        tw.at(i, j).* = a.get(kwtop + i, kwtop + j);
    };
    v.identity();
    // complex windows from `blocking_threshold` by the multishift QR, as faer's
    // (its real AED keeps `lahqr`: `if true || jw < blocking_threshold`)
    const infqr = if (comptime !isComplex(T))
        real_schur.lahqr(io, T, true, tw, v, s.re[kwtop..ihi], s.im[kwtop..ihi], 0, jw)
    else if (jw >= schur_multishift.blocking_threshold) cw: {
        const k = try schur_multishift.multishift(al, io, T, true, tw, v, s[kwtop..ihi], 0, jw);
        for (0..jw) |j| for (@min(j + 2, jw)..jw) |r| {
            tw.at(r, j).* = ops.zero(T);
        };
        break :cw k;
    } else complex_schur.lahqr(T, true, tw, v, s[kwtop..ihi], 0, jw);
    // the deflation test, bottom up, each undeflatable block moved up
    var ns = jw;
    var ilst = infqr;
    while (ilst < ns) {
        const pair = !isComplex(T) and ns > 1 and !ops.isZero(T, tw.get(ns - 1, ns - 2));
        if (pair) {
            var t = abs1(T, tw.get(ns - 1, ns - 1)) + @sqrt(abs1(T, tw.get(ns - 1, ns - 2))) * @sqrt(abs1(T, tw.get(ns - 2, ns - 1)));
            if (t == 0) t = abs1(T, s_spike);
            if (@max(abs1(T, mul(T, s_spike, v.get(0, ns - 1))), abs1(T, mul(T, s_spike, v.get(0, ns - 2)))) <= @max(eps * t, small_num)) {
                ns -= 2;
            } else {
                try move(io, T, tw, v, ns - 2, &ilst);
                ilst += 2;
            }
        } else {
            var t = abs1(T, tw.get(ns - 1, ns - 1));
            if (t == 0) t = abs1(T, s_spike);
            if (abs1(T, s_spike) * abs1(T, v.get(0, ns - 1)) <= @max(eps * t, small_num)) {
                ns -= 1;
            } else {
                try move(io, T, tw, v, ns - 1, &ilst);
                ilst += 1;
            }
        }
    }
    if (ns == 0) s_spike = ops.zero(T);
    if (ns == jw) return .{ .ns = ns - infqr, .nd = 0 };
    if (comptime isComplex(T)) sortComplex(T, tw, v, infqr, ns) else try sortReal(io, T, tw, v, infqr, ns);
    // the window's eigenvalues, in their new order
    var i: usize = 0;
    while (i < jw) {
        if (!isComplex(T) and i + 1 < jw and !ops.isZero(T, tw.get(i + 1, i))) {
            if (comptime !isComplex(T)) {
                const e = real_schur.eig22(T, tw.get(i, i), tw.get(i, i + 1), tw.get(i + 1, i), tw.get(i + 1, i + 1));
                s.re[kwtop + i] = e[0][0];
                s.im[kwtop + i] = e[0][1];
                s.re[kwtop + i + 1] = e[1][0];
                s.im[kwtop + i + 1] = e[1][1];
            }
            i += 2;
        } else {
            setValue(T, s, kwtop + i, tw.get(i, i));
            i += 1;
        }
    }
    if (!ops.isZero(T, s_spike)) try respike(al, io, T, tw, v, wv.col(0), ns, jw);
    if (kwtop > 0) a.at(kwtop, kwtop - 1).* = mul(T, s_spike, conj(T, v.get(0, 0)));
    for (0..jw) |j| for (0..@min(j + 2, jw)) |r| {
        a.at(kwtop + r, kwtop + j).* = tw.get(r, j);
    };
    try schur_sweep.applyWindow(al, io, T, want_t, a, z, ilo, ihi, v, kwtop, wh, wv);
    return .{ .ns = ns - infqr, .nd = jw - ns };
}

/// A real eigenvalue (its imaginary part 0) or a complex one into `s`.
fn setValue(comptime T: type, s: Values(T), i: usize, x: T) void {
    if (comptime isComplex(T)) {
        s[i] = x;
    } else {
        s.re[i] = x;
        s.im[i] = 0;
    }
}

/// `schur_move` (`dtrexc.f`, `ztrexc.f`): the block at `ifst` of `tw` to
/// `ilst`, which ends at the moved block's first row; a rejected real swap
/// leaves it where it stopped.
fn move(io: Io, comptime T: type, tw: Mat(T), v: Mat(T), ifst: usize, ilst: *usize) Error!void {
    if (comptime isComplex(T)) {
        trexc_move.moveComplex(T, tw.rows, tw.ptr, tw.ld, v.ptr, v.ld, ifst + 1, ilst.* + 1);
        return;
    }
    var f = ifst + 1;
    var l = ilst.* + 1;
    _ = try trexc_move.moveReal(io, T, tw.rows, tw.ptr, tw.ld, v.ptr, v.ld, &f, &l);
    ilst.* = l - 1;
}

/// The undeflated blocks `infqr..ns` of the real `tw` bubble-sorted by
/// `|λ|` (2 x 2 blocks by `|t_ii| + √|t_i+1,i| √|t_i,i+1|`), largest first,
/// as `dlaqr3.f` does (faer's sorts the deflated rows `ns..jw` instead); a
/// rejected move leaves its block. 1-based indices, as the reference's.
fn sortReal(io: Io, comptime F: type, tw: Mat(F), v: Mat(F), infqr: usize, ns: usize) Error!void {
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

/// The complex `tw`'s diagonal `infqr..ns` selection-sorted by `abs1`,
/// largest first, as `zlaqr3.f` does (faer's bubble-sorts the deflated rows
/// `ns..jw` instead).
fn sortComplex(comptime T: type, tw: Mat(T), v: Mat(T), infqr: usize, ns: usize) void {
    for (infqr..ns) |i| {
        var best = i;
        for (i + 1..ns) |j| {
            if (abs1(T, tw.get(j, j)) > abs1(T, tw.get(best, best))) best = j;
        }
        if (best != i) trexc_move.moveComplex(T, tw.rows, tw.ptr, tw.ld, v.ptr, v.ld, best + 1, i + 1);
    }
}

/// The spike's first `ns` entries reflected to one, the reflection applied
/// to `tw` from both sides and to `v`'s columns, then `tw`'s leading `ns`
/// square reduced to Hessenberg form again, its reflections applied to the
/// rest of `tw` and to `v`. `vv` (`ns`) is workspace.
fn respike(al: Allocator, io: Io, comptime T: type, tw: Mat(T), v: Mat(T), vv: [*]T, ns: usize, jw: usize) Error!void {
    const add = ops.add;
    for (0..ns) |i| vv[i] = conj(T, v.get(0, i));
    var beta = vv[0];
    const info = hh.make(io, T, &beta, ns - 1, vv + 1, 1, null, 0);
    vv[0] = ops.one(T);
    const tau = ops.scalar(T, -1 / info.tau);
    const tmp = try al.alloc(T, jw);
    defer al.free(tmp);
    // `tw[0..ns, :] -= tau vv (vvᴴ tw)`
    for (0..jw) |j| {
        var s = ops.zero(T);
        for (0..ns) |r| s = add(T, s, mul(T, conj(T, vv[r]), tw.get(r, j)));
        tmp[j] = s;
    }
    for (0..jw) |j| for (0..ns) |r| {
        tw.at(r, j).* = add(T, tw.get(r, j), mul(T, mul(T, tau, vv[r]), tmp[j]));
    };
    // `tw[:, 0..ns]` and `v[:, 0..ns]` `-= tau (m vv) vvᴴ`
    for ([_]Mat(T){ tw, v }) |m| {
        for (0..jw) |r| {
            var s = ops.zero(T);
            for (0..ns) |c| s = add(T, s, mul(T, m.get(r, c), vv[c]));
            tmp[r] = s;
        }
        for (0..ns) |c| for (0..jw) |r| {
            m.at(r, c).* = add(T, m.get(r, c), mul(T, mul(T, tau, tmp[r]), conj(T, vv[c])));
        };
    }
    vv[0] = beta;
    if (ns < 2) return;
    const factor = try ops.alloc(T, al, 1, ns - 1);
    defer ops.free(T, al, factor);
    try hessenberg.hessenberg(al, io, T, tw.sub(0, 0, ns, ns), factor);
    const basis = tw.sub(1, 0, ns - 1, ns - 1);
    try hh.applySequenceTransposed(al, io, T, basis, factor, true, tw.sub(1, ns, ns - 1, jw - ns));
    try hh.applySequenceRight(al, io, T, basis, factor, false, false, v.sub(0, 1, jw, ns - 1));
}
