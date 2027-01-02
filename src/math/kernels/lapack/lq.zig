//! LQ: `?GELQF`, `?ORGLQ` and `?ORMLQ` behind Reference-LAPACK's arguments
//! (`dgelqf.f`, `dorglq.f`, `dormlq.f` and their `z` forms, 3.12.0 as
//! OpenBLAS v0.3.34-317 ships it), by libflame 5.2.0's `FLA_LQ_UT` method
//! (`src/map/lapack2flamec/FLA_gelqf.c`; no code ported) on faer's
//! reflections (`householder.zig`, MIT) run on `Aᴴ`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const hh = @import("householder.zig");
const qr = @import("qr.zig");
const scratch_block = @import("scratch.zig");
const portable = @import("../blas/portable.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Float = types.Float;
const isComplex = types.isComplex;
const Trans = types.Trans;
const Side = types.Side;
const Error = ops.Error;

/// What `gelqf` returns: a slice too short (`a`, or `tau` under
/// `min(m, n)`) or a leading dimension too small, and the allocator's and
/// cancellation.
pub const GelqfError = interface.ShapeError || Allocator.Error || Io.Cancelable;
/// What `orglq` returns: `TooManyRows` for `m > n`, `TooManyReflections`
/// for `k > m`, and `GelqfError`'s.
pub const OrglqError = error{TooManyRows} || interface.ReflectionsError || GelqfError;
/// What `ormlq` returns: a `trans` other than `n`, `t` or `c` (complex: `n`
/// or `c`), `TooManyReflections` for `k` past the side's order, and
/// `GelqfError`'s.
pub const OrmlqError = interface.TransError || interface.ReflectionsError || GelqfError;

/// `?GELQF`: `A = L Q` for the `m x n` `A`: `L` on and below the diagonal,
/// `Q = H(k-1)ᴴ ... H(0)ᴴ` (`k = min(m, n)`) as reflections right of it
/// (`conj(v)` in row `i` past column `i`) and their `tau`s in `tau` (`k`).
pub fn gelqf(allocator: Allocator, io: Io, comptime T: type, m: usize, n: usize, a: []T, lda: usize, tau: []T) GelqfError!void {
    comptime ops.requireFloat(T, "gelqf");
    try util.holds(a.len, m, n, lda);
    if (tau.len < @min(m, n)) return error.SliceTooShort;
    if (m == 0 or n == 0) return;
    const am: Mat(T) = .{ .ptr = a.ptr, .rows = m, .cols = n, .ld = lda };
    const b = try ops.alloc(T, allocator, am.cols, am.rows);
    defer ops.free(T, allocator, b);
    adjoint(T, am, b);
    try factor(allocator, io, T, b, tau.ptr);
    adjoint(T, b, am);
}

/// `gelqf`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn gelqfWith(cache: *ScratchCache, io: Io, comptime T: type, m: usize, n: usize, a: []T, lda: usize, tau: []T) GelqfError!void {
    return gelqf(cache.allocator(), io, T, m, n, a, lda, tau);
}

/// `dst := srcᴴ`; real on the core's `omatcopy_k_ct` (`alpha` 1 is exact),
/// complex as loops, where its `alpha` would touch signed zeros (issue #1447),
/// in tiles: a row of `dst` a column of `src` was 8% of `cunmlq` at n = 256
/// on the M6 (#1455).
fn adjoint(comptime T: type, src: Mat(T), dst: Mat(T)) void {
    if (comptime !isComplex(T)) {
        if (src.rows == 0 or src.cols == 0) return;
        _ = portable.kernel(T, interface.table(T), .omatcopy_k_ct)(@intCast(src.rows), @intCast(src.cols), 1, src.ptr, @intCast(src.ld), dst.ptr, @intCast(dst.ld));
        return;
    }
    // 16 elements of a `dst` column: 128 bytes of `c`, an Apple core's line
    const tile = 16;
    var c0: usize = 0;
    while (c0 < src.cols) : (c0 += tile) {
        var r0: usize = 0;
        while (r0 < src.rows) : (r0 += tile) {
            for (c0..@min(c0 + tile, src.cols)) |j| for (r0..@min(r0 + tile, src.rows)) |i| {
                dst.at(j, i).* = ops.conj(T, src.get(i, j));
            };
        }
    }
}

/// QR of `a` in place by blocks with the UT transform, LAPACK's `tau`s
/// (`min(rows, cols)`) out.
pub fn factor(al: Allocator, io: Io, comptime T: type, a: Mat(T), tau: [*]T) Error!void {
    const F = Float(T);
    const m = a.rows;
    const n = a.cols;
    const k = @min(m, n);
    if (k == 0) return;
    const bs = qr.blockSize(m, n);
    const h = try ops.alloc(T, al, bs, bs);
    defer ops.free(T, al, h);
    const w = try al.alloc(T, n);
    defer al.free(w);
    var j: usize = 0;
    while (j < k) : (j += bs) {
        const jb = @min(bs, k - j);
        // the panel, one reflection at a time
        for (j..j + jb) |c| {
            const tail = m - c - 1;
            const v = a.col(c) + c + 1;
            const info = hh.make(io, T, a.at(c, c), tail, v, 1, null, 0);
            h.at(c - j, c - j).* = ops.scalar(T, info.tau);
            const tau_inv = 1 / info.tau;
            tau[c] = ops.scalar(T, tau_inv);
            const rest = j + jb - c - 1;
            if (tau_inv < std.math.floatMin(F) or rest == 0) continue;
            // w := A01 + vᴴ A11, w := -w / tau; A01 += w, A11 += v wᵀ
            for (w[0..rest], 0..) |*x, i| x.* = a.get(c, c + 1 + i);
            try blas_calls.gemv(al, io, T, .u, ops.one(T), a.sub(c + 1, c + 1, tail, rest), v, 1, ops.one(T), w.ptr, 1);
            for (w[0..rest], 0..) |*x, i| {
                x.* = ops.neg(T, ops.mulReal(T, x.*, tau_inv));
                const p = a.at(c, c + 1 + i);
                p.* = ops.add(T, p.*, x.*);
            }
            try blas_calls.ger(al, io, T, ops.one(T), v, 1, w.ptr, 1, a.sub(c + 1, c + 1, tail, rest));
        }
        if (j + jb >= n) continue;
        // the block's factor, then the rest: M := Hᴴ M
        const vb = a.sub(j, j, m - j, jb);
        const t = h.sub(0, 0, jb, jb);
        try hh.blockFactor(al, io, T, vb, t);
        try hh.applyBlock(al, io, T, vb, t, false, true, a.sub(j, j + jb, m - j, n - j - jb));
    }
}

/// `V = (A's first k rows)ᴴ`, `nq x k`, allocated.
fn basisOf(al: Allocator, comptime T: type, a: Mat(T), k: usize) Allocator.Error!Mat(T) {
    const v = try ops.alloc(T, al, a.cols, k);
    adjoint(T, a.sub(0, 0, k, a.cols), v);
    return v;
}

/// `?ORGLQ`, `?UNGLQ`: the `m x n` `Q` with orthonormal rows, the first `m`
/// of `H(k-1)ᴴ ... H(0)ᴴ`, over the reflections `gelqf` left in `A`'s first
/// `k` rows.
pub fn orglq(allocator: Allocator, io: Io, comptime T: type, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrglqError!void {
    comptime ops.requireFloat(T, "orglq");
    if (m > n) return error.TooManyRows;
    if (k > m) return error.TooManyReflections;
    try util.holds(a.len, m, n, lda);
    if (tau.len < k) return error.SliceTooShort;
    if (m == 0) return;
    const am: Mat(T) = .{ .ptr = a.ptr, .rows = m, .cols = n, .ld = lda };
    if (k == 0) return am.identity();
    const v = try basisOf(allocator, T, am, k);
    defer ops.free(T, allocator, v);
    const h = try qr.factorsOf(allocator, io, T, v, tau.ptr);
    defer ops.free(T, allocator, h);
    // Qᴴ's first m columns: Q_b I, Q_b = H(0) ... H(k-1)
    const g = try ops.alloc(T, allocator, am.cols, am.rows);
    defer ops.free(T, allocator, g);
    g.identity();
    try hh.applySequence(allocator, io, T, v, h, false, g);
    adjoint(T, g, am);
}

/// `orglq`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn orglqWith(cache: *ScratchCache, io: Io, comptime T: type, m: usize, n: usize, k: usize, a: []T, lda: usize, tau: []const T) OrglqError!void {
    return orglq(cache.allocator(), io, T, m, n, k, a, lda, tau);
}

/// `?ORMLQ`, `?UNMLQ`: `C := op(Q) C` (side `l`) or `C op(Q)` (side `r`),
/// `op` by `trans` (`t` and `c` both `Qᴴ`), for the `m x n` `C` and the
/// `Q` of `k` reflections in `A`'s first `k` rows (`m` columns for `l`, `n`
/// for `r`). Only `A`'s strictly upper part is read.
pub fn ormlq(allocator: Allocator, io: Io, comptime T: type, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmlqError!void {
    comptime ops.requireFloat(T, "ormlq");
    try interface.takesAdjoint(T, trans);
    const nq = if (side == .l) m else n;
    if (k > nq) return error.TooManyReflections;
    try util.holds(a.len, k, nq, lda);
    try util.holds(c.len, m, n, ldc);
    if (tau.len < k) return error.SliceTooShort;
    if (m == 0 or n == 0 or k == 0) return;
    const am: Mat(T) = .{ .ptr = @constCast(a.ptr), .rows = k, .cols = nq, .ld = lda };
    const cm: Mat(T) = .{ .ptr = c.ptr, .rows = m, .cols = n, .ld = ldc };
    try scratch_block.call(allocator, qr.multiplyBytes(T, side, nq, k, m, n), Error!void, multiply, .{ io, T, side, trans != .n, am, tau.ptr, cm });
}

/// `ormlq`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn ormlqWith(cache: *ScratchCache, io: Io, comptime T: type, side: Side, trans: Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, c: []T, ldc: usize) OrmlqError!void {
    return ormlq(cache.allocator(), io, T, side, trans, m, n, k, a, lda, tau, c, ldc);
}

/// `ormlq` after its checks: `adjoint` takes `Qᴴ`.
fn multiply(al: Allocator, io: Io, comptime T: type, side: Side, adjoint_q: bool, am: Mat(T), tau: [*]const T, cm: Mat(T)) Error!void {
    const v = try basisOf(al, T, am, am.rows);
    defer ops.free(T, al, v);
    const h = try qr.factorsOf(al, io, T, v, tau);
    defer ops.free(T, al, h);
    // Q = Q_bᴴ; Q C = Q_bᴴ C; C Q = C Q_bᴴ
    switch (side) {
        .l => if (adjoint_q) try hh.applySequence(al, io, T, v, h, false, cm) else try hh.applySequenceTransposed(al, io, T, v, h, true, cm),
        .r => try hh.applySequenceRight(al, io, T, v, h, false, !adjoint_q, cm),
    }
}

// ---- tests -----------------------------------------------------------------------

const testing = std.testing;
const check = @import("../blas/_test/check.zig");
const lcheck = @import("_test/check.zig");
const test_io = @import("../blas/_test/io.zig");
const blas = rstd.math.kernels.blas;
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const test_types = lcheck.test_types;

const thresh = lcheck.thresh;

/// `dlqt01.f`'s ratios: `‖L - A Qᴴ‖ / (n ‖A‖ eps)` and `‖I - Q Qᴴ‖ /
/// (n eps)` below the threshold, `Q` (`n x n`) from `orglq`; then
/// `dlqt03.f`'s: `ormlq` against `Q` for every side and `op`.
fn lqCase(comptime T: type, al: Allocator, m: usize, n: usize, seed: u64) !void {
    const F = Float(T);
    const eps = std.math.floatEps(F);
    const k = @min(m, n);
    const a0 = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a0);
    check.fill(T, a0.ptr[0 .. m * n], seed);
    const a = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, a);
    a.copyFrom(a0);
    const tau = try al.alloc(T, @max(k, 1));
    defer al.free(tau);
    try gelqf(al, check.io, T, m, n, a.slice(), a.ld, tau);
    var anorm: F = 0;
    for (a0.ptr[0 .. m * n]) |v| anorm = @max(anorm, ops.abs(T, v));
    const q = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, q);
    q.fill(ops.zero(T));
    for (0..n) |j| for (0..k) |i| {
        q.at(i, j).* = a.get(i, j);
    };
    try orglq(al, check.io, T, n, n, k, q.slice(), n, tau);
    const nf: F = @floatFromInt(@max(n, 1));
    // L = A Qᴴ, zero right of its diagonal
    const l = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, l);
    lcheck.mul(T, false, a0, true, q, l);
    const want = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, want);
    for (0..n) |j| for (0..m) |i| {
        want.at(i, j).* = if (j <= i) a.get(i, j) else ops.zero(T);
    };
    try lcheck.expectNear(T, "gelqf L", l, want, thresh * nf * eps * @max(anorm, 1));
    const g = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, g);
    lcheck.mul(T, false, q, true, q, g);
    const id = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, id);
    id.identity();
    try lcheck.expectNear(T, "orglq Q Qᴴ", g, id, thresh * nf * eps);
    // ormlq on random C, both sides, against Q's products
    if (k == 0) return;
    const ops_list: []const types.Trans = if (comptime isComplex(T)) &.{ .n, .c } else &.{ .n, .t };
    for ([_]Side{ .l, .r }) |side| for (ops_list) |tr| {
        const cr = if (side == .l) n else 5;
        const cc = if (side == .l) 5 else n;
        const c = try ops.alloc(T, al, cr, cc);
        defer ops.free(T, al, c);
        check.fill(T, c.ptr[0 .. cr * cc], seed + 9);
        const r = try ops.alloc(T, al, cr, cc);
        defer ops.free(T, al, r);
        // Q here is orglq's full n x n, op(Q) = Q or Qᴴ
        if (side == .l) lcheck.mul(T, tr != .n, q, false, c, r) else lcheck.mul(T, false, c, tr != .n, q, r);
        try ormlq(al, check.io, T, side, tr, cr, cc, k, a.slice(), a.ld, tau, c.slice(), c.ld);
        try lcheck.expectNear(T, "ormlq", c, r, thresh * nf * eps * 4);
    };
}

test "lapack gelqf: L = A Qᴴ and Q Qᴴ = I (orglq), ormlq on both sides, square, wide, tall, blocked" {
    const al = testing.allocator;
    inline for (test_types) |T| {
        for ([_][2]usize{ .{ 1, 1 }, .{ 1, 4 }, .{ 3, 5 }, .{ 5, 3 }, .{ 10, 10 }, .{ 40, 70 }, .{ 70, 40 } }) |mn| {
            try lqCase(T, al, mn[0], mn[1], mn[0] * 97 + mn[1]);
        }
    }
}

test "lapack gelqf: a zero row and a zero matrix give tau = 0; empty; bad arguments" {
    const al = testing.allocator;
    inline for (test_types) |T| {
        var a = [_]T{ ops.zero(T), ops.zero(T), ops.zero(T), ops.zero(T) };
        var tau = [_]T{ ops.one(T), ops.one(T) };
        try gelqf(al, check.io, T, 2, 2, &a, 2, &tau);
        for (tau) |t| try testing.expect(ops.isZero(T, t));
        for (a) |v| try testing.expect(ops.isZero(T, v));
        try gelqf(al, check.io, T, 0, 2, &a, 1, &tau);
    }
    var a: [4]f64 = undefined;
    var tau: [2]f64 = undefined;
    try testing.expectError(error.LeadingDimensionTooSmall, gelqf(al, check.io, f64, 2, 2, &a, 1, &tau));
    try testing.expectError(error.SliceTooShort, gelqf(al, check.io, f64, 2, 3, &a, 2, &tau));
    try testing.expectError(error.SliceTooShort, gelqf(al, check.io, f64, 2, 2, &a, 2, tau[0..1]));
    try testing.expectError(error.TooManyRows, orglq(al, check.io, f64, 2, 1, 1, &a, 2, &tau));
    try testing.expectError(error.TooManyReflections, orglq(al, check.io, f64, 2, 2, 3, &a, 2, &tau));
    try testing.expectError(error.LeadingDimensionTooSmall, orglq(al, check.io, f64, 2, 2, 1, &a, 1, &tau));
    try testing.expectError(error.UnsupportedTranspose, ormlq(al, check.io, f64, .l, .r, 2, 2, 1, &a, 1, &tau, &a, 2));
    try testing.expectError(error.UnsupportedTranspose, ormlq(al, check.io, types.Complex64, .l, .t, 0, 0, 0, @ptrCast(&a), 1, @ptrCast(&tau), @ptrCast(&a), 1));
    try testing.expectError(error.TooManyReflections, ormlq(al, check.io, f64, .r, .n, 2, 1, 2, &a, 2, &tau, &a, 2));
    try testing.expectError(error.LeadingDimensionTooSmall, ormlq(al, check.io, f64, .l, .n, 2, 2, 2, &a, 1, &tau, &a, 2));
    try testing.expectError(error.LeadingDimensionTooSmall, ormlq(al, check.io, f64, .l, .n, 2, 2, 1, &a, 1, &tau, &a, 1));
}

test "lapack gelqf: one worker's bits at any worker count" {
    if (comptime !test_io.hosted) return error.SkipZigTest;
    _ = blas.coreName();
    const al = testing.allocator;
    var runs: test_io.WorkerRuns = .init(al);
    defer runs.deinit();
    inline for (.{ f64, types.Complex32 }) |T| {
        const m = 90;
        const n = 300;
        const a0 = try al.alloc(T, m * n);
        defer al.free(a0);
        check.fill(T, a0, 5);
        var outs: [3][]T = undefined;
        for (&outs) |*o| o.* = try al.alloc(T, m * n + m);
        defer for (outs) |o| al.free(o);
        for (0..test_io.worker_runs.len) |c| {
            const io = runs.io(c);
            @memcpy(outs[c][0 .. m * n], a0);
            try gelqf(al, io, T, m, n, outs[c][0 .. m * n], m, outs[c][m * n ..]);
        }
        try test_io.expectSameBytes(outs);
    }
}
