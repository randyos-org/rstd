//! The multishift QR sweep from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `multishift_qr_sweep`, `introduce_bulges`, `move_bulges_down`,
//! `remove_bulges` and `move_bulge` of `faer/src/linalg/evd/schur/`'s
//! `real_schur.rs` and `complex_schur.rs` (LAPACK's `xLAQR5`), one generic
//! form: the complex conjugates its reflectors' parts where the real has
//! none. `ns` shifts are chased down the active block `ilo..ihi` as a chain
//! of tightly packed 3 x 3 bulges; each window's reflectors gather in `U`,
//! applied to the rest of `A` and `Z` by `gemm`. `U`, `WH` and `WV` live in
//! `A`'s strictly lower part, as faer's and `xLAQR0`'s do, so it is left
//! unspecified there.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const hh = @import("householder.zig");
const blas_calls = @import("blas_calls.zig");
const real_schur = @import("real_schur.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Mat = ops.Mat;
const Error = ops.Error;
const add = ops.add;
const sub = ops.sub;
const mul = ops.mul;
const conj = ops.conj;
const abs1 = ops.abs1;

/// One shift: real `(re, im)`, complex `λ`.
pub fn Shift(comptime T: type) type {
    return if (isComplex(T)) T else [2]Float(T);
}

/// The shifts: real `re` and `im` (conjugate pairs adjacent), complex `λ`s.
pub fn Shifts(comptime T: type) type {
    return if (isComplex(T)) []const T else struct { re: []const Float(T), im: []const Float(T) };
}

fn shiftCount(comptime T: type, s: Shifts(T)) usize {
    return if (comptime isComplex(T)) s.len else s.re.len;
}

fn shiftAt(comptime T: type, s: Shifts(T), k: usize) Shift(T) {
    return if (comptime isComplex(T)) s[k] else .{ s.re[k], s.im[k] };
}

/// One sweep of the shifts `s` (used from the end) over `a`'s Hessenberg
/// rows and columns `ilo..ihi`; with `want_t` the whole of `T` is kept, else
/// only the block; `z` (`n x n`), when given, times the reflectors. `n` at
/// least 12; an odd shift is dropped, and at most `3 ((n - 3) / 3 / 4)` are
/// used.
pub fn sweep(al: Allocator, io: Io, comptime T: type, want_t: bool, a: Mat(T), z: ?Mat(T), s: Shifts(T), ilo: usize, ihi: usize) Error!void {
    const F = Float(T);
    const n = a.rows;
    std.debug.assert(n >= 12);
    const n_block_max = (n - 3) / 3;
    const n_shifts_max = @min(ihi - ilo - 1, @max(2, 3 * (n_block_max / 4)));
    var n_shifts = @min(shiftCount(T, s), n_shifts_max);
    if (n_shifts % 2 == 1) n_shifts -= 1;
    const n_bulges = n_shifts / 2;
    if (n_bulges == 0) return;
    const nbd = @min(2 * n_shifts, n_block_max);
    const v = try al.alloc([3]T, n_bulges);
    defer al.free(v);
    @memset(v, @splat(ops.zero(T)));
    const eps = std.math.floatEps(F);
    var c: Sweep(T) = .{
        .al = al,
        .io = io,
        .want_t = want_t,
        .a = a,
        .z = z,
        .ilo = ilo,
        .ihi = ihi,
        .s = s,
        .v = v,
        .n_shifts = n_shifts,
        .n_bulges = n_bulges,
        .nbd = nbd,
        .u = a.sub(n - nbd, 0, nbd, nbd),
        .wh = a.sub(n - nbd, nbd, nbd, n - 2 * nbd - 3),
        .wv = a.sub(nbd + 3, 0, n - 2 * nbd - 3, nbd),
        .eps = eps,
        .small_num = std.math.floatMin(F) / eps * @as(F, @floatFromInt(n)),
    };
    try c.introduce();
    try c.moveDown();
    try c.remove();
}

fn Sweep(comptime T: type) type {
    const F = Float(T);
    return struct {
        al: Allocator,
        io: Io,
        want_t: bool,
        a: Mat(T),
        z: ?Mat(T),
        ilo: usize,
        ihi: usize,
        s: Shifts(T),
        /// Each bulge's reflector: `tau` (real), then its essential part.
        v: [][3]T,
        n_shifts: usize,
        n_bulges: usize,
        /// `n_block_desired`.
        nbd: usize,
        u: Mat(T),
        wh: Mat(T),
        wv: Mat(T),
        eps: F,
        small_num: F,
        /// `i_pos_block`.
        pos: usize = 0,

        const Self = @This();

        /// `introduce_bulges`: the bulges into the block's top window.
        fn introduce(c: *Self) Error!void {
            const a = c.a;
            const n_block = @min(c.nbd, c.ihi - c.ilo);
            const uw = c.u.sub(0, 0, n_block, n_block);
            uw.identity();
            const istart_m = c.ilo;
            const istop_m = c.ilo + n_block;
            for (c.ilo..c.ilo + n_block - 2) |last| {
                const active = @min(c.n_bulges, (last - c.ilo) / 2 + 1);
                for (0..active) |b| {
                    const i = last - 2 * b;
                    const sh = c.shifts(b);
                    if (i == c.ilo) {
                        shiftColumn(T, a.sub(c.ilo, c.ilo, 3, 3), &c.v[b], sh[0], sh[1]);
                        c.v[b][0] = reflect(c.io, T, &c.v[b], 3);
                    } else moveBulge(c.io, T, a.sub(i - 1, i - 1, 4, 4), &c.v[b], sh[0], sh[1]);
                    c.chase(b, i, istart_m);
                }
                for (0..active) |b| {
                    const i = last - 2 * b;
                    left(T, a, c.v[b], i, i + 1, istop_m);
                }
                for (0..active) |b| {
                    const i = last - 2 * b;
                    right(T, uw, c.v[b], 0, @min(uw.rows, 2 * (last - c.ilo) + 3), i - c.ilo);
                }
            }
            try c.update(uw, c.ilo);
            c.pos = c.ilo + n_block - c.n_shifts;
        }

        /// `move_bulges_down`: the chain a window at a time.
        fn moveDown(c: *Self) Error!void {
            const a = c.a;
            while (c.pos + c.nbd < c.ihi) {
                const pos = c.pos;
                const n_pos = @min(c.nbd - c.n_shifts, c.ihi - c.n_shifts - 1 - pos);
                const n_block = c.n_shifts + n_pos;
                const uw = c.u.sub(0, 0, n_block, n_block);
                uw.identity();
                const istop_m = pos + n_block;
                for (pos + c.n_shifts - 2..pos + c.n_shifts - 2 + n_pos) |last| {
                    for (0..c.n_bulges) |b| {
                        const i = last - 2 * b;
                        const sh = c.shifts(b);
                        moveBulge(c.io, T, a.sub(i - 1, i - 1, 4, 4), &c.v[b], sh[0], sh[1]);
                        c.chase(b, i, pos);
                    }
                    for (0..c.n_bulges) |b| {
                        const i = last - 2 * b;
                        left(T, a, c.v[b], i, i + 1, istop_m);
                    }
                    c.accumulate(uw, last, 0);
                }
                try c.update(uw, pos);
                c.pos += n_pos;
            }
        }

        /// `remove_bulges`: the chain out through the block's bottom.
        fn remove(c: *Self) Error!void {
            const a = c.a;
            const pos = c.pos;
            const ihi = c.ihi;
            const n_block = ihi - pos;
            const uw = c.u.sub(0, 0, n_block, n_block);
            uw.identity();
            const istop_m = ihi;
            for (pos + c.n_shifts - 2..ihi + c.n_shifts - 1) |last| {
                // Rust's empty ranges: past the last bulge, none
                const first = @min(if (last + 3 > ihi) (last + 3 - ihi) / 2 else 0, c.n_bulges);
                for (first..c.n_bulges) |b| {
                    const i = last - 2 * b;
                    if (i == ihi - 2) {
                        // a 2 x 2 reflector for the last bulge's remains
                        const hcol = a.col(i - 1) + i;
                        var beta = hcol[0];
                        const info = hh.make(c.io, T, &beta, 1, hcol + 1, 1, null, 0);
                        const t0: F = 1 / info.tau;
                        const v1 = hcol[1];
                        hcol[0] = beta;
                        hcol[1] = ops.zero(T);
                        c.v[b] = .{ ops.scalar(T, t0), v1, ops.zero(T) };
                        const t1 = ops.mulReal(T, v1, t0);
                        for (pos..i + 2) |j| two(T, a.at(j, i), a.at(j, i + 1), v1, t0, conj(T, t1));
                        for (i..istop_m) |j| two(T, a.at(i, j), a.at(i + 1, j), conj(T, v1), t0, t1);
                        for (0..uw.rows) |j| two(T, uw.at(j, i - pos), uw.at(j, i - pos + 1), v1, t0, conj(T, t1));
                    } else {
                        const sh = c.shifts(b);
                        moveBulge(c.io, T, a.sub(i - 1, i - 1, 4, 4), &c.v[b], sh[0], sh[1]);
                        c.chase(b, i, pos);
                    }
                }
                const first2 = @min(if (last + 4 > ihi) (last + 4 - ihi) / 2 else 0, c.n_bulges);
                for (first2..c.n_bulges) |b| {
                    const i = last - 2 * b;
                    left(T, a, c.v[b], i, i + 1, istop_m);
                }
                c.accumulate(uw, last, first2);
            }
            try c.update(uw, pos);
        }

        /// Bulge `b`'s reflector at `i` on the window's rows from `istart_m`
        /// and on its own column, then the deflation test there.
        fn chase(c: *const Self, b: usize, i: usize, istart_m: usize) void {
            right(T, c.a, c.v[b], istart_m, i + 3, i);
            left(T, c.a, c.v[b], i, i, i + 1);
            c.deflate(i);
        }

        /// Bulge `b`'s two shifts, from the end of the list.
        fn shifts(c: *const Self, b: usize) [2]Shift(T) {
            const k = shiftCount(T, c.s) - 1 - 2 * b;
            return .{ shiftAt(T, c.s, k), shiftAt(T, c.s, k - 1) };
        }

        /// The bulges' reflectors into `U`'s columns, past the window's
        /// first `pos` (`i1`, `i2` as faer's).
        fn accumulate(c: *const Self, uw: Mat(T), last: usize, first: usize) void {
            const pos = c.pos;
            const lag = last + 2 - pos - c.n_shifts;
            for (first..c.n_bulges) |b| {
                const i = last - 2 * b;
                right(T, uw, c.v[b], (i - pos) - lag, @min(uw.rows, (last - pos) + lag + 3), i - pos);
            }
        }

        /// A small subdiagonal at `(i, i - 1)` set to zero, by `xLAHQR`'s
        /// test (`abs1`, `|re| + |im|`, for complex).
        fn deflate(c: *const Self, i: usize) void {
            const a = c.a;
            if (i <= c.ilo or ops.isZero(T, a.get(i, i - 1))) return;
            var tst1 = abs1(T, a.get(i - 1, i - 1)) + abs1(T, a.get(i, i));
            if (tst1 == 0) {
                if (i > c.ilo + 1) tst1 += abs1(T, a.get(i - 1, i - 2));
                if (i > c.ilo + 2) tst1 += abs1(T, a.get(i - 1, i - 3));
                if (i > c.ilo + 3) tst1 += abs1(T, a.get(i - 1, i - 4));
                if (i + 1 < c.ihi) tst1 += abs1(T, a.get(i + 1, i));
                if (i + 2 < c.ihi) tst1 += abs1(T, a.get(i + 2, i));
                if (i + 3 < c.ihi) tst1 += abs1(T, a.get(i + 3, i));
            }
            if (abs1(T, a.get(i, i - 1)) >= @max(c.eps * tst1, c.small_num)) return;
            const sub_ = abs1(T, a.get(i, i - 1));
            const sup = abs1(T, a.get(i - 1, i));
            const ab = @max(sub_, sup);
            const ba = @min(sub_, sup);
            const diff = abs1(T, sub(T, a.get(i, i), a.get(i - 1, i - 1)));
            const aa = @max(abs1(T, a.get(i, i)), diff);
            const bb = @min(abs1(T, a.get(i, i)), diff);
            const s = aa + ab;
            if (ba * (ab / s) <= @max(c.eps * (bb * (aa / s)), c.small_num)) a.at(i, i - 1).* = ops.zero(T);
        }

        fn update(c: *const Self, uw: Mat(T), off: usize) Error!void {
            return applyWindow(c.al, c.io, T, c.want_t, c.a, c.z, c.ilo, c.ihi, uw, off, c.wh, c.wv);
        }
    };
}

/// A window's `U` (square, at rows and columns `off..`) applied to the rest
/// of `a` and to `z`: `Uᴴ A` right of the window, `A U` above it, `Z U`,
/// through `wh` and `wv` a workspace's width at a time; the whole of `T`
/// with `want_t`, else the block `ilo..ihi`. For the sweep and the
/// deflation (`schur_deflate.zig`).
pub fn applyWindow(al: Allocator, io: Io, comptime T: type, want_t: bool, a: Mat(T), z: ?Mat(T), ilo: usize, ihi: usize, uw: Mat(T), off: usize, wh: Mat(T), wv: Mat(T)) Error!void {
    const n = a.rows;
    const n_block = uw.rows;
    const one = ops.one(T);
    const zero = ops.zero(T);
    const adjoint = blas_calls.Op.of(true, isComplex(T));
    const istart_m: usize = if (want_t) 0 else ilo;
    const istop_m: usize = if (want_t) n else ihi;
    var i = off + n_block;
    while (i < istop_m) {
        const w = @min(istop_m - i, wh.cols);
        const s = a.sub(off, i, n_block, w);
        const t = wh.sub(0, 0, n_block, w);
        try blas_calls.gemm(al, io, T, adjoint, .n, one, uw, s, zero, t);
        s.copyFrom(t);
        i += w;
    }
    i = istart_m;
    while (i < off) {
        const h = @min(off - i, wv.rows);
        const s = a.sub(i, off, h, n_block);
        const t = wv.sub(0, 0, h, n_block);
        try blas_calls.gemm(al, io, T, .n, .n, one, s, uw, zero, t);
        s.copyFrom(t);
        i += h;
    }
    const zm = z orelse return;
    i = 0;
    while (i < n) {
        const h = @min(n - i, wv.rows);
        const s = zm.sub(i, off, h, n_block);
        const t = wv.sub(0, 0, h, n_block);
        try blas_calls.gemm(al, io, T, .n, .n, one, s, uw, zero, t);
        s.copyFrom(t);
        i += h;
    }
}

/// `I - tau v vᴴ` from the right on columns `k..k + 3` of rows `r0..r1`
/// (none if `r0 >= r1`, as Rust's ranges), `v = (tau, v1, v2)`, `tau` real.
fn right(comptime T: type, m: Mat(T), v: [3]T, r0: usize, r1: usize, k: usize) void {
    const t = ops.re(T, v[0]);
    const c1 = conj(T, v[1]);
    const c2 = conj(T, v[2]);
    for (@min(r0, r1)..r1) |j| {
        const sum = add(T, add(T, m.get(j, k), mul(T, v[1], m.get(j, k + 1))), mul(T, v[2], m.get(j, k + 2)));
        const s0 = ops.mulReal(T, sum, t);
        m.at(j, k).* = sub(T, m.get(j, k), s0);
        m.at(j, k + 1).* = sub(T, m.get(j, k + 1), mul(T, s0, c1));
        m.at(j, k + 2).* = sub(T, m.get(j, k + 2), mul(T, s0, c2));
    }
}

/// `I - tau v vᴴ` from the left on rows `k..k + 3` of columns `c0..c1`.
fn left(comptime T: type, m: Mat(T), v: [3]T, k: usize, c0: usize, c1: usize) void {
    const t = ops.re(T, v[0]);
    const v1 = conj(T, v[1]);
    const v2 = conj(T, v[2]);
    for (@min(c0, c1)..c1) |j| {
        const sum = add(T, add(T, m.get(k, j), mul(T, v1, m.get(k + 1, j))), mul(T, v2, m.get(k + 2, j)));
        const s0 = ops.mulReal(T, sum, t);
        m.at(k, j).* = sub(T, m.get(k, j), s0);
        m.at(k + 1, j).* = sub(T, m.get(k + 1, j), mul(T, s0, v[1]));
        m.at(k + 2, j).* = sub(T, m.get(k + 2, j), mul(T, s0, v[2]));
    }
}

/// A 2 x 2 reflector's step on the pair `x`, `y`: `sum = x + w y`,
/// `x -= tau sum`, `y -= sum t`.
fn two(comptime T: type, x: *T, y: *T, w: T, tau: Float(T), t: T) void {
    const sum = add(T, x.*, mul(T, w, y.*));
    x.* = sub(T, x.*, ops.mulReal(T, sum, tau));
    y.* = sub(T, y.*, mul(T, sum, t));
}

/// The reflection taking `v[0..nr]` to `beta e0`: `v[0]` becomes `beta`,
/// the rest its essential part; returns LAPACK's `tau` (real; faer's
/// `1 / tau`).
fn reflect(io: Io, comptime T: type, v: *[3]T, nr: usize) T {
    const info = hh.make(io, T, &v[0], nr - 1, v[1..].ptr, 1, null, 0);
    return ops.scalar(T, 1 / info.tau);
}

/// `lahqr_shiftcolumn`: the first column of `(H - s1)(H - s2)` for the
/// leading 3 x 3 `h`, scaled; real shifts as `(re, im)`.
fn shiftColumn(comptime T: type, h: Mat(T), v: *[3]T, s1: Shift(T), s2: Shift(T)) void {
    if (comptime !isComplex(T)) return real_schur.shiftColumn(T, h, 3, v, s1, s2);
    const s = abs1(T, sub(T, h.get(0, 0), s2)) + abs1(T, h.get(1, 0)) + abs1(T, h.get(2, 0));
    if (s == 0) {
        v.* = @splat(ops.zero(T));
        return;
    }
    const s_inv = 1 / s;
    const h10s = ops.mulReal(T, h.get(1, 0), s_inv);
    const h20s = ops.mulReal(T, h.get(2, 0), s_inv);
    const d = sub(T, sub(T, add(T, h.get(0, 0), h.get(1, 1)), s1), s2);
    const e = sub(T, sub(T, add(T, h.get(0, 0), h.get(2, 2)), s1), s2);
    v[0] = add(T, add(T, mul(T, sub(T, h.get(0, 0), s1), ops.mulReal(T, sub(T, h.get(0, 0), s2), s_inv)), mul(T, h.get(0, 1), h10s)), mul(T, h.get(0, 2), h20s));
    v[1] = add(T, mul(T, h10s, d), mul(T, h.get(1, 2), h20s));
    v[2] = add(T, mul(T, h20s, e), mul(T, h10s, h.get(2, 1)));
}

/// `move_bulge`: the bulge in `h` (4 x 4, from its row and column 1) one
/// step down, its reflector into `v`; where the new bulge collapses, a fresh
/// one from the shifts if it fits within rounding.
fn moveBulge(io: Io, comptime T: type, h: Mat(T), v: *[3]T, s1: Shift(T), s2: Shift(T)) void {
    const eps = std.math.floatEps(Float(T));
    const zero = ops.zero(T);
    const refsum = mul(T, ops.mulReal(T, v[2], ops.re(T, v[0])), h.get(3, 2));
    h.at(3, 0).* = ops.neg(T, refsum);
    h.at(3, 1).* = ops.neg(T, mul(T, refsum, conj(T, v[1])));
    h.at(3, 2).* = sub(T, h.get(3, 2), mul(T, refsum, conj(T, v[2])));
    v.* = .{ h.get(1, 0), h.get(2, 0), h.get(3, 0) };
    const tau = reflect(io, T, v, 3);
    const beta = v[0];
    v[0] = tau;
    if (!ops.isZero(T, h.get(3, 0)) or !ops.isZero(T, h.get(3, 1)) or !ops.isZero(T, h.get(3, 2))) {
        h.at(1, 0).* = beta;
        h.at(2, 0).* = zero;
        h.at(3, 0).* = zero;
        return;
    }
    var vt: [3]T = undefined;
    shiftColumn(T, h.sub(1, 1, 3, 3), &vt, s1, s2);
    vt[0] = reflect(io, T, &vt, 3);
    const r = add(T, mul(T, conj(T, vt[0]), h.get(1, 0)), mul(T, conj(T, vt[1]), h.get(2, 0)));
    if (abs1(T, sub(T, h.get(2, 0), mul(T, r, vt[1]))) + abs1(T, mul(T, r, vt[2])) > eps * (abs1(T, h.get(0, 0)) + abs1(T, h.get(1, 1)) + abs1(T, h.get(2, 2)))) {
        h.at(1, 0).* = beta;
    } else {
        h.at(1, 0).* = sub(T, h.get(1, 0), r);
        v.* = vt;
    }
    h.at(2, 0).* = zero;
    h.at(3, 0).* = zero;
}
