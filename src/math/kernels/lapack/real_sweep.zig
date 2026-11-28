//! The real multishift QR sweep from faer v0.24.4
//! (<https://codeberg.org/sarah-quinones/faer>, commit 0ecd846, MIT):
//! `faer/src/linalg/evd/schur/real_schur.rs`'s `multishift_qr_sweep`,
//! `introduce_bulges`, `move_bulges_down`, `remove_bulges` and `move_bulge`
//! (LAPACK's `xLAQR5`). `ns` shifts are chased down the active block
//! `ilo..ihi` as a chain of tightly packed 3 x 3 bulges; each window's
//! reflectors gather in `U`, applied to the rest of `A` and `Z` by `gemm`.
//! `U`, `WH` and `WV` live in `A`'s strictly lower part, as faer's and
//! `xLAQR0`'s do, so it is left unspecified there.

const std = @import("std");
const ops = @import("ops.zig");
const hh = @import("householder.zig");
const blas_calls = @import("blas_calls.zig");
const real_schur = @import("real_schur.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Error = ops.Error;

/// One sweep of the shifts `s_re`, `s_im` (conjugate pairs adjacent, used
/// from the end) over `a`'s Hessenberg rows and columns `ilo..ihi`; with
/// `want_t` the whole of `T` is kept, else only the block; `z` (`n x n`),
/// when given, times the reflectors. `n` at least 12; an odd shift is
/// dropped, and at most `3 ((n - 3) / 3 / 4)` are used.
pub fn sweep(al: Allocator, io: Io, comptime F: type, want_t: bool, a: Mat(F), z: ?Mat(F), s_re: []const F, s_im: []const F, ilo: usize, ihi: usize) Error!void {
    const n = a.rows;
    std.debug.assert(n >= 12);
    const n_block_max = (n - 3) / 3;
    const n_shifts_max = @min(ihi - ilo - 1, @max(2, 3 * (n_block_max / 4)));
    var n_shifts = @min(s_re.len, n_shifts_max);
    if (n_shifts % 2 == 1) n_shifts -= 1;
    const n_bulges = n_shifts / 2;
    if (n_bulges == 0) return;
    const nbd = @min(2 * n_shifts, n_block_max);
    const v = try al.alloc([3]F, @max(n_bulges, 1));
    defer al.free(v);
    @memset(v, .{ 0, 0, 0 });
    const eps = std.math.floatEps(F);
    var c: Sweep(F) = .{
        .al = al,
        .io = io,
        .want_t = want_t,
        .a = a,
        .z = z,
        .ilo = ilo,
        .ihi = ihi,
        .s_re = s_re,
        .s_im = s_im,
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

fn Sweep(comptime F: type) type {
    return struct {
        al: Allocator,
        io: Io,
        want_t: bool,
        a: Mat(F),
        z: ?Mat(F),
        ilo: usize,
        ihi: usize,
        s_re: []const F,
        s_im: []const F,
        /// Each bulge's reflector: `tau`, then its essential part.
        v: [][3]F,
        n_shifts: usize,
        n_bulges: usize,
        /// `n_block_desired`.
        nbd: usize,
        u: Mat(F),
        wh: Mat(F),
        wv: Mat(F),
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
                        real_schur.shiftColumn(F, a.sub(c.ilo, c.ilo, 3, 3), 3, &c.v[b], sh[0], sh[1]);
                        c.v[b][0] = real_schur.reflect(c.io, F, &c.v[b], 3);
                    } else moveBulge(c.io, F, a.sub(i - 1, i - 1, 4, 4), &c.v[b], sh[0], sh[1]);
                    right(F, a, c.v[b], istart_m, i + 3, i);
                    left(F, a, c.v[b], i, i, i + 1);
                    c.deflate(i);
                }
                for (0..active) |b| {
                    const i = last - 2 * b;
                    left(F, a, c.v[b], i, i + 1, istop_m);
                }
                for (0..active) |b| {
                    const i = last - 2 * b;
                    right(F, uw, c.v[b], 0, @min(uw.rows, 2 * (last - c.ilo) + 3), i - c.ilo);
                }
            }
            try c.update(uw, c.ilo, n_block);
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
                const istart_m = pos;
                const istop_m = pos + n_block;
                for (pos + c.n_shifts - 2..pos + c.n_shifts - 2 + n_pos) |last| {
                    for (0..c.n_bulges) |b| {
                        const i = last - 2 * b;
                        const sh = c.shifts(b);
                        moveBulge(c.io, F, a.sub(i - 1, i - 1, 4, 4), &c.v[b], sh[0], sh[1]);
                        right(F, a, c.v[b], istart_m, i + 3, i);
                        left(F, a, c.v[b], i, i, i + 1);
                        c.deflate(i);
                    }
                    for (0..c.n_bulges) |b| {
                        const i = last - 2 * b;
                        left(F, a, c.v[b], i, i + 1, istop_m);
                    }
                    c.accumulate(uw, last, 0);
                }
                try c.update(uw, pos, n_block);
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
            const istart_m = pos;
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
                        const info = hh.make(c.io, F, &beta, 1, hcol + 1, 1, null, 0);
                        const t0 = 1 / info.tau;
                        const v1 = hcol[1];
                        hcol[0] = beta;
                        hcol[1] = 0;
                        c.v[b] = .{ t0, v1, 0 };
                        const t1 = t0 * v1;
                        for (istart_m..i + 2) |j| {
                            const sum = a.get(j, i) + v1 * a.get(j, i + 1);
                            a.at(j, i).* -= sum * t0;
                            a.at(j, i + 1).* -= sum * t1;
                        }
                        for (i..istop_m) |j| {
                            const sum = a.get(i, j) + v1 * a.get(i + 1, j);
                            a.at(i, j).* -= sum * t0;
                            a.at(i + 1, j).* -= sum * t1;
                        }
                        for (0..uw.rows) |j| {
                            const sum = uw.get(j, i - pos) + v1 * uw.get(j, i - pos + 1);
                            uw.at(j, i - pos).* -= sum * t0;
                            uw.at(j, i - pos + 1).* -= sum * t1;
                        }
                    } else {
                        const sh = c.shifts(b);
                        moveBulge(c.io, F, a.sub(i - 1, i - 1, 4, 4), &c.v[b], sh[0], sh[1]);
                        right(F, a, c.v[b], istart_m, i + 3, i);
                        left(F, a, c.v[b], i, i, i + 1);
                        c.deflate(i);
                    }
                }
                const first2 = @min(if (last + 4 > ihi) (last + 4 - ihi) / 2 else 0, c.n_bulges);
                for (first2..c.n_bulges) |b| {
                    const i = last - 2 * b;
                    left(F, a, c.v[b], i, i + 1, istop_m);
                }
                c.accumulate(uw, last, first2);
            }
            try c.update(uw, pos, n_block);
        }

        /// Bulge `b`'s two shifts, from the end of the list.
        fn shifts(c: *const Self, b: usize) [2][2]F {
            const k = c.s_re.len - 1 - 2 * b;
            return .{ .{ c.s_re[k], c.s_im[k] }, .{ c.s_re[k - 1], c.s_im[k - 1] } };
        }

        /// The bulges' reflectors into `U`'s columns, past the window's
        /// first `pos` (`i1`, `i2` as faer's).
        fn accumulate(c: *const Self, uw: Mat(F), last: usize, first: usize) void {
            const pos = c.pos;
            const lag = last + 2 - pos - c.n_shifts;
            for (first..c.n_bulges) |b| {
                const i = last - 2 * b;
                right(F, uw, c.v[b], (i - pos) - lag, @min(uw.rows, (last - pos) + lag + 3), i - pos);
            }
        }

        /// A small subdiagonal at `(i, i - 1)` set to zero, by `xLAHQR`'s
        /// test.
        fn deflate(c: *const Self, i: usize) void {
            const a = c.a;
            if (i <= c.ilo or a.get(i, i - 1) == 0) return;
            var tst1 = @abs(a.get(i - 1, i - 1)) + @abs(a.get(i, i));
            if (tst1 == 0) {
                if (i > c.ilo + 1) tst1 += @abs(a.get(i - 1, i - 2));
                if (i > c.ilo + 2) tst1 += @abs(a.get(i - 1, i - 3));
                if (i > c.ilo + 3) tst1 += @abs(a.get(i - 1, i - 4));
                if (i + 1 < c.ihi) tst1 += @abs(a.get(i + 1, i));
                if (i + 2 < c.ihi) tst1 += @abs(a.get(i + 2, i));
                if (i + 3 < c.ihi) tst1 += @abs(a.get(i + 3, i));
            }
            if (@abs(a.get(i, i - 1)) >= @max(c.eps * tst1, c.small_num)) return;
            const sub_ = @abs(a.get(i, i - 1));
            const sup = @abs(a.get(i - 1, i));
            const ab = @max(sub_, sup);
            const ba = @min(sub_, sup);
            const diff = @abs(a.get(i, i) - a.get(i - 1, i - 1));
            const aa = @max(@abs(a.get(i, i)), diff);
            const bb = @min(@abs(a.get(i, i)), diff);
            const s = aa + ab;
            if (ba * (ab / s) <= @max(c.eps * (bb * (aa / s)), c.small_num)) a.at(i, i - 1).* = 0;
        }

        fn update(c: *const Self, uw: Mat(F), off: usize, n_block: usize) Error!void {
            std.debug.assert(uw.rows == n_block);
            return applyWindow(c.al, c.io, F, c.want_t, c.a, c.z, c.ilo, c.ihi, uw, off, c.wh, c.wv);
        }
    };
}

/// A window's `U` (square, at rows and columns `off..`) applied to the rest
/// of `a` and to `z`: `Uᵀ A` right of the window, `A U` above it, `Z U`,
/// through `wh` and `wv` a workspace's width at a time; the whole of `T`
/// with `want_t`, else the block `ilo..ihi`. For the sweep and the
/// deflation (`real_deflate.zig`).
pub fn applyWindow(al: Allocator, io: Io, comptime F: type, want_t: bool, a: Mat(F), z: ?Mat(F), ilo: usize, ihi: usize, uw: Mat(F), off: usize, wh: Mat(F), wv: Mat(F)) Error!void {
    const n = a.rows;
    const n_block = uw.rows;
    const istart_m: usize = if (want_t) 0 else ilo;
    const istop_m: usize = if (want_t) n else ihi;
    var i = off + n_block;
    while (i < istop_m) {
        const w = @min(istop_m - i, wh.cols);
        const s = a.sub(off, i, n_block, w);
        const t = wh.sub(0, 0, n_block, w);
        try blas_calls.gemm(al, io, F, .t, .n, 1, uw, s, 0, t);
        s.copyFrom(t);
        i += w;
    }
    i = istart_m;
    while (i < off) {
        const h = @min(off - i, wv.rows);
        const s = a.sub(i, off, h, n_block);
        const t = wv.sub(0, 0, h, n_block);
        try blas_calls.gemm(al, io, F, .n, .n, 1, s, uw, 0, t);
        s.copyFrom(t);
        i += h;
    }
    const zm = z orelse return;
    i = 0;
    while (i < n) {
        const h = @min(n - i, wv.rows);
        const s = zm.sub(i, off, h, n_block);
        const t = wv.sub(0, 0, h, n_block);
        try blas_calls.gemm(al, io, F, .n, .n, 1, s, uw, 0, t);
        s.copyFrom(t);
        i += h;
    }
}

// `I - tau v vᵀ` from the right on columns `k..k + 3` of rows `r0..r1`
/// (none if `r0 >= r1`, as Rust's ranges), `v = (tau, v1, v2)`.
fn right(comptime F: type, m: Mat(F), v: [3]F, r0: usize, r1: usize, k: usize) void {
    for (@min(r0, r1)..r1) |j| {
        const sum = m.get(j, k) + v[1] * m.get(j, k + 1) + v[2] * m.get(j, k + 2);
        const s0 = sum * v[0];
        m.at(j, k).* -= s0;
        m.at(j, k + 1).* -= s0 * v[1];
        m.at(j, k + 2).* -= s0 * v[2];
    }
}

/// The same from the left on rows `k..k + 3` of columns `c0..c1`.
fn left(comptime F: type, m: Mat(F), v: [3]F, k: usize, c0: usize, c1: usize) void {
    for (@min(c0, c1)..c1) |j| {
        const sum = m.get(k, j) + v[1] * m.get(k + 1, j) + v[2] * m.get(k + 2, j);
        const s0 = sum * v[0];
        m.at(k, j).* -= s0;
        m.at(k + 1, j).* -= s0 * v[1];
        m.at(k + 2, j).* -= s0 * v[2];
    }
}

/// `move_bulge`: the bulge in `h` (4 x 4, from its row and column 1) one
/// step down, its reflector into `v`; where the new bulge collapses, a fresh
/// one from the shifts if it fits within rounding.
fn moveBulge(io: Io, comptime F: type, h: Mat(F), v: *[3]F, s1: [2]F, s2: [2]F) void {
    const eps = std.math.floatEps(F);
    const refsum = (v[2] * v[0]) * h.get(3, 2);
    h.at(3, 0).* = -refsum;
    h.at(3, 1).* = -refsum * v[1];
    h.at(3, 2).* -= refsum * v[2];
    v.* = .{ h.get(1, 0), h.get(2, 0), h.get(3, 0) };
    const tau = real_schur.reflect(io, F, v, 3);
    const beta = v[0];
    v[0] = tau;
    if (h.get(3, 0) != 0 or h.get(3, 1) != 0 or h.get(3, 2) != 0) {
        h.at(1, 0).* = beta;
        h.at(2, 0).* = 0;
        h.at(3, 0).* = 0;
        return;
    }
    var vt: [3]F = undefined;
    real_schur.shiftColumn(F, h.sub(1, 1, 3, 3), 3, &vt, s1, s2);
    vt[0] = real_schur.reflect(io, F, &vt, 3);
    const r = vt[0] * h.get(1, 0) + vt[1] * h.get(2, 0);
    if (@abs(h.get(2, 0) - r * vt[1]) + @abs(r * vt[2]) > eps * (@abs(h.get(0, 0)) + @abs(h.get(1, 1)) + @abs(h.get(2, 2)))) {
        h.at(1, 0).* = beta;
    } else {
        h.at(1, 0).* -= r;
        v.* = vt;
    }
    h.at(2, 0).* = 0;
    h.at(3, 0).* = 0;
}
