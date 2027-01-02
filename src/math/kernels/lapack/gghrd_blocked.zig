//! `gghrd`'s blocked form, for `ggev`'s reduction: faer v0.24.4's
//! `generalized_hessenberg` and `apply_U_from_the_right`
//! (`faer/src/linalg/gevd/gen_hessenberg/mod.rs`, MIT), Reference-LAPACK's
//! `xGGHD3` (`lapack-netlib/SRC/zgghd3.f`, OpenBLAS v0.3.34-317) at `ILO =
//! 1`, `IHI = n`: a block of columns' rotations accumulated into small
//! unitary factors, which `gemm` and `trmm` apply to the rest (#761).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const gghrd_reduce = @import("gghrd.zig");
const blas = rstd.math.kernels.blas;
const coretypes = @import("../blas/cpu/coretypes.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const Mat = ops.Mat;
const Error = ops.Error;
const SchurVectors = gghrd_reduce.SchurVectors;
const scalar = ops.scalar;
const zero = ops.zero;
const one = ops.one;
const add = ops.add;
const sub = ops.sub;
const mul = ops.mul;
const conj = ops.conj;
const neg = ops.neg;
const mulReal = ops.mulReal;
const givens = gghrd_reduce.givens;
const rotCols = gghrd_reduce.rotCols;

/// faer's `GeneralizedHessenbergParams` block size; up to it, `gghrd`.
pub const block_size = 32;

/// The least order `gghrdAll` runs blocked: where it beat `gghrd` at one
/// thread and all cores on this core type (#977), else faer's past
/// `block_size`.
pub fn blockedFrom(comptime T: type) usize {
    const i: usize = switch (T) {
        f32 => 0,
        types.Complex32 => 1,
        f64 => 2,
        types.Complex64 => 3,
        else => return block_size + 1,
    };
    return coreOrders()[i];
}

/// `blockedFrom`'s orders for f32, Complex32, f64 and Complex64: raced on
/// Zen 3 and the M6 (#977), Haswell's (the Intel Mac, #761) elsewhere.
fn coreOrders() [4]usize {
    const core = blas.coreType();
    if (@TypeOf(core) == ?coretypes.X86CoreType) if (core) |c| if (c == .zen) return .{ 256, 256, 256, 256 };
    if (@TypeOf(core) == ?coretypes.Arm64CoreType) if (core) |c| if (c == .vortexm4) return .{ 256, 96, block_size + 1, 64 };
    return .{ 64, 128, 256, 384 };
}

/// `gghrd` on the whole pencil (`lo = 0`, `hi = n`; shapes checked by the
/// caller), for `ggev` and `gges`: blocked from `blockedFrom(T)` on.
pub fn gghrdAll(al: Allocator, io: Io, comptime T: type, compq: SchurVectors, compz: SchurVectors, n: usize, a: []T, lda: usize, b: []T, ldb: usize, q: []T, ldq: usize, z: []T, ldz: usize) Error!void {
    if (n < blockedFrom(T)) return gghrd_reduce.gghrd(T, compq, compz, n, 0, n, a, lda, b, ldb, q, ldq, z, ldz) catch unreachable;
    return gghrdBlocked(al, io, T, compq, compz, n, a, lda, b, ldb, q, ldq, z, ldz);
}

/// faer's `generalized_hessenberg` on the whole pencil: `gghrd` up to
/// `block_size`, else blocked.
pub fn gghrdBlocked(al: Allocator, io: Io, comptime T: type, compq: SchurVectors, compz: SchurVectors, n: usize, a: []T, lda: usize, b: []T, ldb: usize, q: []T, ldq: usize, z: []T, ldz: usize) Error!void {
    if (n <= block_size) return gghrd_reduce.gghrd(T, compq, compz, n, 0, n, a, lda, b, ldb, q, ldq, z, ldz) catch unreachable;
    const am: Mat(T) = .{ .ptr = a.ptr, .rows = n, .cols = n, .ld = lda };
    const bm: Mat(T) = .{ .ptr = b.ptr, .rows = n, .cols = n, .ld = ldb };
    const qm: ?Mat(T) = if (compq == .none) null else .{ .ptr = q.ptr, .rows = n, .cols = n, .ld = ldq };
    const zm: ?Mat(T) = if (compz == .none) null else .{ .ptr = z.ptr, .rows = n, .cols = n, .ld = ldz };
    if (qm) |m| if (compq == .from_identity) identity(T, m);
    if (zm) |m| if (compz == .from_identity) identity(T, m);
    for (0..n - 1) |j| for (j + 1..n) |i| {
        bm.at(i, j).* = zero(T);
    };
    try blocked(al, io, T, am, bm, qm, compq == .from_identity, zm, compz == .from_identity);
}

fn identity(comptime T: type, m: Mat(T)) void {
    gghrd_reduce.identity(T, m.rows, m.slice(), m.ld);
}

/// The factors of one block: `w0` (`nblst` square) for the last rows, then
/// `n2nb` of `2 nnb` square, each for `2 nnb` rows above.
fn Factors(comptime T: type) type {
    return struct {
        w0: Mat(T),
        w1: Mat(T),
        nnb: usize,
        n2nb: usize,

        const Self = @This();

        fn u(f: Self, idx: usize) Mat(T) {
            return f.w1.sub(0, idx * 2 * f.nnb, 2 * f.nnb, 2 * f.nnb);
        }

        fn reset(f: Self) void {
            identity(T, f.w0);
            for (0..f.n2nb) |idx| identity(T, f.u(idx));
        }
    };
}

/// faer's `generalized_hessenberg` past its unblocked case (`n > block_size`).
fn blocked(al: Allocator, io: Io, comptime T: type, a: Mat(T), b: Mat(T), q: ?Mat(T), q_is_i: bool, z: ?Mat(T), z_is_i: bool) Error!void {
    const n = a.rows;
    const ld = 2 * block_size;
    // the largest `n2nb`, the first block's
    const n2nb_max = (n - 2) / @min(block_size, n - 2) -| 1;
    const buf = try al.alloc(T, ld * ld * (1 + n2nb_max) + ld * n + ld);
    defer al.free(buf);
    const tmp = buf[ld * ld * (1 + n2nb_max) ..][0 .. ld * n];
    const v = buf[ld * ld * (1 + n2nb_max) + ld * n ..];
    var jcol: usize = 0;
    while (jcol < n - 2) {
        const nnb: usize = @min(block_size, n - 2 - jcol);
        const top = if (jcol < 2) 0 else jcol + 1;
        const n2nb = (n - 2 - jcol) / nnb -| 1;
        const nblst = (n - 1 - jcol) - n2nb * nnb;
        const f: Factors(T) = .{
            .w0 = .{ .ptr = buf.ptr, .rows = nblst, .cols = nblst, .ld = ld },
            .w1 = .{ .ptr = buf.ptr + ld * ld, .rows = 2 * nnb, .cols = 2 * nnb * n2nb, .ld = ld },
            .nnb = nnb,
            .n2nb = n2nb,
        };
        const jr = n - nblst;
        // the rows' rotations, applied to `B` and to `A`'s block as they come
        f.reset();
        for (jcol..jcol + nnb) |j| {
            rowRotations(T, a, b, j);
            accumulate(T, a, b, f, jcol, j, false);
            rowsOfB(T, a, b, j, top);
            columnsOfA(T, a, b, j, top);
            if (j < jcol + nnb - 1) nextColumn(T, a, f, jcol, j, v);
        }
        // the rest of `A` and `Q` by the factors
        const cola = n - jcol - nnb;
        try leftFirst(al, io, T, f.w0, a.sub(jr, jcol + nnb, nblst, cola), tmp);
        var j0 = jr;
        var idx: usize = 0;
        while (j0 > jcol + nnb) : (idx += 1) {
            j0 -= nnb;
            try leftBlock(al, io, T, f.u(idx), a.sub(j0, jcol + nnb, 2 * nnb, cola), tmp);
        }
        if (q) |m| try rightAll(al, io, T, f, m, q_is_i, jcol, jr, tmp);
        // the columns' rotations, for `A` and `B` above `top` and for `Z`
        if (z != null or top > 0) {
            f.reset();
            for (jcol..jcol + nnb) |j| accumulate(T, a, b, f, jcol, j, true);
        } else {
            // `zgghd3.f`'s `ZLASET` of the stored rotations (faer's clears a
            // wider block)
            for (jcol..jcol + nnb) |j| for (j + 2..n) |i| {
                a.at(i, j).* = zero(T);
                b.at(i, j).* = zero(T);
            };
        }
        if (top > 0) for ([_]Mat(T){ a, b }) |m| {
            try rightFirst(al, io, T, m.sub(0, jr, top, nblst), f.w0, tmp);
            j0 = jr;
            idx = 0;
            while (j0 > jcol + nnb) : (idx += 1) {
                j0 -= nnb;
                try rightBlock(al, io, T, m.sub(0, j0, top, 2 * nnb), f.u(idx), tmp);
            }
        };
        if (z) |m| try rightAll(al, io, T, f, m, z_is_i, jcol, jr, tmp);
        jcol += nnb;
    }
}

/// Zeroes `A(j + 2.., j)` by rotations of rows `i - 1` and `i`, keeping `c`
/// in `A(i, j)` and `s` in `B(i, j)`.
fn rowRotations(comptime T: type, a: Mat(T), b: Mat(T), j: usize) void {
    var i = a.rows;
    while (i > j + 2) {
        i -= 1;
        const g = givens(T, a.get(i - 1, j), a.get(i, j));
        a.at(i - 1, j).* = g.r;
        a.at(i, j).* = scalar(T, g.c);
        b.at(i, j).* = g.s;
    }
}

/// Column `j`'s stored rotations into `f`: the rows' (`cols` false) or the
/// columns' (`cols`, clearing them as it goes).
fn accumulate(comptime T: type, a: Mat(T), b: Mat(T), f: Factors(T), jcol: usize, j: usize, comptime cols: bool) void {
    const n = a.rows;
    const nnb = f.nnb;
    const nblst = f.w0.rows;
    var len = 2 + j - jcol;
    const jrow = j + f.n2nb * nnb + 2;
    var i = n;
    while (i > jrow) : (len += 1) {
        i -= 1;
        const cs = take(T, a, b, i, j, cols);
        const col = nblst - (n - i) - 1;
        for (nblst - len..nblst) |jj| rotFactor(T, f.w0, jj, col, cs.c, cs.s);
    }
    var j0 = jrow;
    var idx: usize = 0;
    while (j0 > j + 2) : (idx += 1) {
        j0 -= nnb;
        const u = f.u(idx);
        var start = nnb;
        var ulen = 2 + j - jcol;
        var col = nnb + j - jcol;
        var r = j0 + nnb;
        while (r > j0) : (ulen += 1) {
            r -= 1;
            const cs = take(T, a, b, r, j, cols);
            col -= 1;
            start -= 1;
            for (start..start + ulen) |jj| rotFactor(T, u, jj, col, cs.c, cs.s);
        }
    }
}

/// The rotation stored at `(i, j)`, its `s` conjugated for the columns' and
/// then cleared.
fn take(comptime T: type, a: Mat(T), b: Mat(T), i: usize, j: usize, comptime cols: bool) struct { c: Float(T), s: T } {
    const c = ops.re(T, a.get(i, j));
    const s = b.get(i, j);
    if (!cols) return .{ .c = c, .s = s };
    a.at(i, j).* = zero(T);
    b.at(i, j).* = zero(T);
    return .{ .c = c, .s = conj(T, s) };
}

/// Columns `col` and `col + 1` of a factor's row `jj` by `(c, s)`.
fn rotFactor(comptime T: type, u: Mat(T), jj: usize, col: usize, c: Float(T), s: T) void {
    const t0 = u.get(jj, col);
    const t1 = u.get(jj, col + 1);
    u.at(jj, col + 1).* = sub(T, mulReal(T, t1, c), mul(T, s, t0));
    u.at(jj, col).* = add(T, mulReal(T, t0, c), mul(T, conj(T, s), t1));
}

/// Column `j`'s row rotations on `B`'s columns `j + 1..`, each new fill-in
/// `B(jj + 1, jj)` zeroed by a rotation of columns `jj + 1` and `jj`
/// (rows `top..jj + 1`), kept in `A(jj + 1, j)` and `B(jj + 1, j)`.
fn rowsOfB(comptime T: type, a: Mat(T), b: Mat(T), j: usize, top: usize) void {
    const n = a.rows;
    var jj = n;
    while (jj > j + 1) {
        jj -= 1;
        var i = @min(n, jj + 2);
        while (i > j + 2) {
            i -= 1;
            const c = ops.re(T, a.get(i, j));
            const s = b.get(i, j);
            const t0 = b.get(i - 1, jj);
            const t1 = b.get(i, jj);
            b.at(i, jj).* = sub(T, mulReal(T, t1, c), mul(T, conj(T, s), t0));
            b.at(i - 1, jj).* = add(T, mulReal(T, t0, c), mul(T, s, t1));
        }
        if (jj + 1 < n) {
            const g = givens(T, b.get(jj + 1, jj + 1), b.get(jj + 1, jj));
            b.at(jj + 1, jj + 1).* = g.r;
            b.at(jj + 1, jj).* = zero(T);
            rotCols(T, g.c, g.s, b.slice(), b.ld, jj + 1, jj, top, jj + 1);
            a.at(jj + 1, j).* = scalar(T, g.c);
            b.at(jj + 1, j).* = neg(T, conj(T, g.s));
        }
    }
}

/// Column `j`'s column rotations on `A`'s rows `top..`, three at a time.
fn columnsOfA(comptime T: type, a: Mat(T), b: Mat(T), j: usize, top: usize) void {
    const n = a.rows;
    const rest = (n - 2 - j) % 3;
    var i = n - 1 - j;
    while (i > rest + 1) {
        i -= 3;
        const c0 = ops.re(T, a.get(j + i + 1, j));
        const s0 = neg(T, b.get(j + i + 1, j));
        const c1 = ops.re(T, a.get(j + i + 2, j));
        const s1 = neg(T, b.get(j + i + 2, j));
        const c2 = ops.re(T, a.get(j + i + 3, j));
        const s2 = neg(T, b.get(j + i + 3, j));
        for (top..n) |k| {
            const t0 = a.get(k, j + i);
            const t1 = a.get(k, j + i + 1);
            const t2 = a.get(k, j + i + 2);
            const t3 = a.get(k, j + i + 3);
            a.at(k, j + i + 3).* = add(T, mulReal(T, t3, c2), mul(T, t2, conj(T, s2)));
            const x2 = sub(T, mulReal(T, t2, c2), mul(T, t3, s2));
            a.at(k, j + i + 2).* = add(T, mulReal(T, x2, c1), mul(T, t1, conj(T, s1)));
            const x1 = sub(T, mulReal(T, t1, c1), mul(T, x2, s1));
            a.at(k, j + i + 1).* = add(T, mulReal(T, x1, c0), mul(T, t0, conj(T, s0)));
            a.at(k, j + i).* = sub(T, mulReal(T, t0, c0), mul(T, x1, s0));
        }
    }
    // faer's `trot`: `rot` by `-conj(s)`
    i = rest;
    while (i >= 1) : (i -= 1) {
        const c = ops.re(T, a.get(j + i + 1, j));
        const s = b.get(j + i + 1, j);
        rotCols(T, c, neg(T, conj(T, s)), a.slice(), a.ld, j + i + 1, j + i, top, n);
    }
}

/// `A(.., j + 1)` by the row rotations so far, so column `j + 1` can take
/// its own: `w0ᴴ` on the last `nblst` rows, each `Uᴴ` on its `nnb + len`
/// (their triangles as faer's `tr::matmul` reads them).
fn nextColumn(comptime T: type, a: Mat(T), f: Factors(T), jcol: usize, j: usize, v: []T) void {
    const n = a.rows;
    const nnb = f.nnb;
    const nblst = f.w0.rows;
    const len = j - jcol + 1;
    const x = a.col(j + 1);
    const jr = n - nblst;
    for (0..nblst) |c| v[c] = adjDot(T, f.w0, c, if (c < len) 0 else c - len, nblst, x + jr);
    @memcpy(x[jr..n], v[0..nblst]);
    var j0 = jr;
    var idx: usize = 0;
    while (j0 > jcol + nnb) : (idx += 1) {
        j0 -= nnb;
        const u = f.u(idx);
        for (0..nnb + len) |c| {
            const lo = if (c < len) 0 else c - len;
            const hi = if (c < len) nnb + c + 1 else nnb + len;
            v[c] = adjDot(T, u, c, lo, hi, x + j0);
        }
        @memcpy(x[j0 .. j0 + nnb + len], v[0 .. nnb + len]);
    }
}

/// `Σ conj(u(k, c)) x[k]` over `k` in `lo..hi`.
fn adjDot(comptime T: type, u: Mat(T), c: usize, lo: usize, hi: usize, x: [*]const T) T {
    var s = zero(T);
    for (lo..hi) |k| s = add(T, s, mul(T, conj(T, u.get(k, c)), x[k]));
    return s;
}

/// `tmp` as an `r x c` matrix.
fn scratch(comptime T: type, tmp: []T, r: usize, c: usize) Mat(T) {
    std.debug.assert(r * c <= tmp.len);
    return .{ .ptr = tmp.ptr, .rows = r, .cols = c, .ld = @max(r, 1) };
}

fn copy(comptime T: type, dst: Mat(T), src: Mat(T)) void {
    for (0..src.cols) |j| @memcpy(dst.col(j)[0..src.rows], src.col(j)[0..src.rows]);
}

/// `M := w0ᴴ M`.
fn leftFirst(al: Allocator, io: Io, comptime T: type, w0: Mat(T), m: Mat(T), tmp: []T) Error!void {
    const w = scratch(T, tmp, m.rows, m.cols);
    try blas_calls.gemm(al, io, T, .c, .n, one(T), w0, m, zero(T), w);
    copy(T, m, w);
}

/// `M := Uᴴ M`, `U = [U11 U12; U21 U22]` (`2k` square) with `U12` lower and
/// `U21` upper triangular: faer's block update of `A`'s rows.
fn leftBlock(al: Allocator, io: Io, comptime T: type, u: Mat(T), m: Mat(T), tmp: []T) Error!void {
    const k = u.rows / 2;
    const c = m.cols;
    const w = scratch(T, tmp, 2 * k, c);
    const m1 = m.sub(0, 0, k, c);
    const m2 = m.sub(k, 0, k, c);
    const w1 = w.sub(0, 0, k, c);
    const w2 = w.sub(k, 0, k, c);
    copy(T, w1, m2);
    try blas_calls.tri(al, io, T, false, true, .c, false, one(T), u.sub(k, 0, k, k), w1);
    try blas_calls.gemm(al, io, T, .c, .n, one(T), u.sub(0, 0, k, k), m1, one(T), w1);
    copy(T, w2, m1);
    try blas_calls.tri(al, io, T, false, false, .c, false, one(T), u.sub(0, k, k, k), w2);
    try blas_calls.gemm(al, io, T, .c, .n, one(T), u.sub(k, k, k, k), m2, one(T), w2);
    copy(T, m, w);
}

/// `M := M w0`.
fn rightFirst(al: Allocator, io: Io, comptime T: type, m: Mat(T), w0: Mat(T), tmp: []T) Error!void {
    if (m.rows == 0) return;
    const w = scratch(T, tmp, m.rows, m.cols);
    try blas_calls.gemm(al, io, T, .n, .n, one(T), m, w0, zero(T), w);
    copy(T, m, w);
}

/// `M := M U`: faer's `apply_U_from_the_right`.
fn rightBlock(al: Allocator, io: Io, comptime T: type, m: Mat(T), u: Mat(T), tmp: []T) Error!void {
    if (m.rows == 0) return;
    const k = u.rows / 2;
    const r = m.rows;
    const w = scratch(T, tmp, r, 2 * k);
    const m1 = m.sub(0, 0, r, k);
    const m2 = m.sub(0, k, r, k);
    const w1 = w.sub(0, 0, r, k);
    const w2 = w.sub(0, k, r, k);
    copy(T, w1, m2);
    try blas_calls.triRight(al, io, T, false, true, .n, false, one(T), u.sub(k, 0, k, k), w1);
    try blas_calls.gemm(al, io, T, .n, .n, one(T), m1, u.sub(0, 0, k, k), one(T), w1);
    copy(T, w2, m1);
    try blas_calls.triRight(al, io, T, false, false, .n, false, one(T), u.sub(0, k, k, k), w2);
    try blas_calls.gemm(al, io, T, .n, .n, one(T), m2, u.sub(k, k, k, k), one(T), w2);
    copy(T, m, w);
}

/// `Q` or `Z` times a block's factors, from row 1 or the block's offset on
/// when it started as the identity (`is_i`), whose rows above are zero there.
fn rightAll(al: Allocator, io: Io, comptime T: type, f: Factors(T), m: Mat(T), is_i: bool, jcol: usize, jr: usize, tmp: []T) Error!void {
    const n = m.rows;
    const nnb = f.nnb;
    const topq = if (is_i) @max(1, jr - jcol) else 0;
    try rightFirst(al, io, T, m.sub(topq, jr, n - topq, f.w0.cols), f.w0, tmp);
    var j0 = jr;
    var idx: usize = 0;
    while (j0 > jcol + nnb) : (idx += 1) {
        j0 -= nnb;
        const t = if (is_i) @max(1, j0 - jcol) else 0;
        try rightBlock(al, io, T, m.sub(t, j0, n - t, 2 * nnb), f.u(idx), tmp);
    }
}
