//! Blocked bidiagonalization for a large `A`, after Reference-LAPACK 3.12's
//! `SRC/zgebrd.f` and `SRC/zlabrd.f` (`dgebrd.f`, `dlabrd.f` real; modified
//! BSD): a panel of `nb` columns reduced with the trailing matrix read twice
//! a column and never written, then two `gemm`s update the rest (issue
//! #1065). Faer's Hermitian reflectors (`householder.make`) and storage, so
//! `bidiag.zig`'s block factors and callers take the result unchanged.

const std = @import("std");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const hh = @import("householder.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Float = ops.Float;
const Error = ops.Error;

/// `zgebrd.f`'s default panel width (`ILAENV`'s `NB` for `xGEBRD`).
pub const panel = 32;
/// `zgebrd.f`'s crossover (`ILAENV`'s `NX` for `xGEBRD`): the last columns
/// from it on take the unblocked reduction.
pub const crossover = 128;

/// The panels of `a` while more than `nx` columns are left, each `nb` wide:
/// the reflections and their `tau`s (`hl.at(0, k)`, `hr.at(0, k)`) as
/// `bidiag.zig`'s loop leaves them; returns the columns reduced.
pub fn panels(al: Allocator, io: Io, comptime T: type, a: Mat(T), hl: Mat(T), hr: Mat(T), nb: usize, nx: usize) Error!usize {
    const m = a.rows;
    const n = a.cols;
    const size = @min(m, n);
    if (size <= nx or nb == 0) return 0;
    const x = try ops.alloc(T, al, m, nb);
    defer ops.free(T, al, x);
    const yt = try ops.alloc(T, al, n, nb);
    defer ops.free(T, al, yt);
    const wt = try ops.alloc(T, al, n, nb);
    defer ops.free(T, al, wt);
    const tmp = try al.alloc(T, 2 * (nb + 1) + n);
    defer al.free(tmp);
    var j0: usize = 0;
    while (size - j0 > nx) : (j0 += nb) {
        const b = @min(nb, size - j0);
        const p = a.sub(j0, j0, m - j0, n - j0);
        try reducePanel(al, io, T, p, hl.sub(0, j0, hl.rows, b), hr.sub(0, j0, hr.rows, @min(b, hr.cols - j0)), b, size - j0, x.sub(0, 0, m - j0, b), yt.sub(0, 0, n - j0, b), wt.sub(0, 0, n - j0, b), tmp);
        const r = p.rows - b;
        const c = p.cols - b;
        if (r == 0 or c == 0) continue;
        const one = ops.one(T);
        const minus = ops.neg(T, one);
        // A22 -= V Y + X W, Y and W kept as their transposes
        try blas_calls.gemm(al, io, T, .n, .t, minus, p.sub(b, 0, r, b), yt.sub(b, 0, c, b), one, p.sub(b, b, r, c));
        try blas_calls.gemm(al, io, T, .n, .t, minus, x.sub(b, 0, r, b), wt.sub(b, 0, c, b), one, p.sub(b, b, r, c));
    }
    return j0;
}

/// `zlabrd.f` on `p`'s first `b` columns, in faer's reflectors: left `H =
/// I - v vᴴ / tau` from each column, `A := A - v y` with `y = vᴴ A / tau`;
/// right from each row's conjugate, `A := A - x wᵀ` with `x = A conj(w) /
/// tau`. `A` stays `A0 - V Y - X W` past the panel until the caller's
/// `gemm`s; `size` is `min` of `p`'s order, past which no right reflection.
fn reducePanel(al: Allocator, io: Io, comptime T: type, p: Mat(T), hl: Mat(T), hr: Mat(T), b: usize, size: usize, x: Mat(T), yt: Mat(T), wt: Mat(T), tmp: []T) Error!void {
    const m = p.rows;
    const n = p.cols;
    const one = ops.one(T);
    const zero = ops.zero(T);
    const minus = ops.neg(T, one);
    x.fill(zero);
    yt.fill(zero);
    wt.fill(zero);
    const t1 = tmp[0 .. b + 1];
    const t2 = tmp[b + 1 ..][0 .. b + 1];
    const wv = tmp[2 * (b + 1) ..][0..n];
    for (0..b) |i| {
        const r = m - i;
        const c = n - i - 1;
        // column i: A0 - V Y - X W
        if (i > 0) {
            try blas_calls.gemv(al, io, T, .n, minus, p.sub(i, 0, r, i), yt.col(0) + i, yt.ld, one, p.col(i) + i, 1);
            try blas_calls.gemv(al, io, T, .n, minus, x.sub(i, 0, r, i), wt.col(0) + i, wt.ld, one, p.col(i) + i, 1);
        }
        const left = hh.make(io, T, p.at(i, i), r - 1, p.col(i) + i + 1, 1, null, 0);
        hl.at(0, i).* = ops.scalar(T, left.tau);
        if (c == 0) continue;
        const tl_inv = 1 / left.tau;
        const beta = p.get(i, i);
        p.at(i, i).* = one;
        const v = p.col(i) + i;
        const y = yt.col(i) + i + 1;
        // y = (vᴴ A0 - (vᴴ V) Y - (vᴴ X) W) / tau, as a column
        try blas_calls.gemv(al, io, T, .u, one, p.sub(i, i + 1, r, c), v, 1, zero, y, 1);
        if (i > 0) {
            try blas_calls.gemv(al, io, T, .u, one, p.sub(i, 0, r, i), v, 1, zero, t1.ptr, 1);
            try blas_calls.gemv(al, io, T, .n, minus, yt.sub(i + 1, 0, c, i), t1.ptr, 1, one, y, 1);
            try blas_calls.gemv(al, io, T, .u, one, x.sub(i, 0, r, i), v, 1, zero, t2.ptr, 1);
            try blas_calls.gemv(al, io, T, .n, minus, wt.sub(i + 1, 0, c, i), t2.ptr, 1, one, y, 1);
        }
        for (y[0..c]) |*e| e.* = ops.mulReal(T, e.*, tl_inv);
        p.at(i, i).* = beta;
        // row i: A0 - V Y - X W, now with this column's y
        const row = p.col(i + 1) + i; // stride p.ld
        for (0..i) |q| t1[q] = p.get(i, q);
        t1[i] = one;
        try blas_calls.gemv(al, io, T, .n, minus, yt.sub(i + 1, 0, c, i + 1), t1.ptr, 1, one, row, p.ld);
        if (i > 0) try blas_calls.gemv(al, io, T, .n, minus, wt.sub(i + 1, 0, c, i), x.col(0) + i, x.ld, one, row, p.ld);
        if (i + 1 == size) continue;
        // the right reflection, as `bidiag.zig` makes it: the row scaled
        // to its norm first, its head scaled back after
        const norm = blas_calls.nrm2(io, T, c, row, p.ld);
        if (norm >= std.math.floatMin(Float(T))) {
            const inv = 1 / norm;
            for (0..c) |j| row[j * p.ld] = ops.mulReal(T, row[j * p.ld], inv);
        } else if (norm != 0) {
            for (0..c) |j| row[j * p.ld] = ops.divReal(T, row[j * p.ld], norm);
        }
        const right = hh.make(io, T, &row[0], c - 1, row + p.ld, p.ld, null, 0);
        hr.at(0, i).* = ops.scalar(T, right.tau);
        row[0] = ops.mulReal(T, row[0], norm);
        const tr_inv = 1 / right.tau;
        wv[0] = one;
        for (1..c) |j| wv[j] = row[j * p.ld];
        @memcpy(wt.col(i)[i + 1 ..][0..c], wv[0..c]);
        // x = (A0 conj(w) - V (Y conj(w)) - X (W conj(w))) / tau
        const xi = x.col(i) + i + 1;
        const rx = r - 1;
        if (rx == 0) continue;
        try blas_calls.gemv(al, io, T, .o, one, p.sub(i + 1, i + 1, rx, c), wv.ptr, 1, zero, xi, 1);
        try blas_calls.gemv(al, io, T, .u, one, yt.sub(i + 1, 0, c, i + 1), wv.ptr, 1, zero, t1.ptr, 1);
        try blas_calls.gemv(al, io, T, .n, minus, p.sub(i + 1, 0, rx, i + 1), t1.ptr, 1, one, xi, 1);
        if (i > 0) {
            try blas_calls.gemv(al, io, T, .u, one, wt.sub(i + 1, 0, c, i), wv.ptr, 1, zero, t2.ptr, 1);
            try blas_calls.gemv(al, io, T, .n, minus, x.sub(i + 1, 0, rx, i), t2.ptr, 1, one, xi, 1);
        }
        for (xi[0..rx]) |*e| e.* = ops.mulReal(T, e.*, tr_inv);
    }
}
