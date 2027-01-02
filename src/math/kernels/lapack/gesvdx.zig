//! `?GESVDX`: selected singular values and vectors, Reference-LAPACK
//! 3.12.0's arguments, ranges and scaling (`lapack-netlib/SRC/dgesvdx.f`,
//! `zgesvdx.f`, OpenBLAS v0.3.34-317; modified BSD) over rstd's own
//! reduction as `svd.zig` makes it (faer v0.24.4's QR first for a tall `A`,
//! its bidiagonalization), the bidiagonal made real by diagonal phases and
//! its selected singular pairs by `bdsvdx` (#985).

const std = @import("std");
const rstd = @import("rstd");
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const hh = @import("householder.zig");
const qr = @import("qr.zig");
const bidiag = @import("bidiag.zig");
const svd = @import("svd.zig");
const golub_kahan = @import("bdsvdx.zig");
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Float = ops.Float;
const isComplex = ops.isComplex;
const VectorJob = interface.VectorJob;
const SpectrumRange = interface.SpectrumRange;

/// What `gesvdx` returns: `EmptyInterval` for `.values` not `lo < hi`,
/// `NegativeBound` for its `lo < 0`, `IndexOutOfRange` for `.indices` not
/// `first <= last < min(m, n)`; `NanInA` for a NaN in `A`, `NoConvergence`
/// for an infinity in it or `bdsvdx`'s failures, `ZeroNormVector` and
/// `IntervalTooSmall` as `bdsvdx`; a slice too short (`a`, `s` under `min(m,
/// n)`, `u` and `vt` under their `count` columns or rows where asked: `min(m,
/// n)`, or `last - first + 1` for `.indices`) or a leading dimension too
/// small; the allocator's and cancellation.
pub const GesvdxError = error{ EmptyInterval, NegativeBound, IndexOutOfRange, IntervalTooSmall, NoConvergence, ZeroNormVector } || interface.NanError || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?GESVDX` (`dgesvdx.f`, `zgesvdx.f`): the singular values of the `m x n`
/// `A` that `range` selects, descending in `s`: `.values` those in `(lo,
/// hi]`, `.indices` the `first`-th to `last`-th largest (0-based); with
/// `jobu` their left vectors in `u`'s first columns (`m` rows), with `jobvt`
/// their right ones conjugated in `vt`'s first rows (`n` columns, as `Vᴴ`).
/// `A` is destroyed. As the reference, `A` is scaled into `[smlnum,
/// bignum]` first; unlike it, a `.values` interval is scaled with it. Returns
/// the count found.
pub fn gesvdx(allocator: Allocator, io: Io, comptime T: type, jobu: VectorJob, jobvt: VectorJob, range: SpectrumRange(Float(T)), m: usize, n: usize, a: []T, lda: usize, s: []Float(T), u: []T, ldu: usize, vt: []T, ldvt: usize) GesvdxError!usize {
    comptime ops.requireFloat(T, "gesvdx");
    const F = Float(T);
    try util.holds(a.len, m, n, lda);
    const minmn = @min(m, n);
    if (minmn > 0) switch (range) {
        .all => {},
        .values => |v| {
            if (v.lo < 0) return error.NegativeBound;
            if (!(v.lo < v.hi)) return error.EmptyInterval;
        },
        .indices => |ix| if (!(ix.first <= ix.last and ix.last < minmn)) return error.IndexOutOfRange,
    };
    if (s.len < minmn) return error.SliceTooShort;
    const most = switch (range) {
        .indices => |ix| if (minmn > 0) ix.last - ix.first + 1 else 0,
        else => minmn,
    };
    const want_u = jobu == .compute;
    const want_v = jobvt == .compute;
    if (want_u) try util.holds(u.len, m, most, ldu);
    if (want_v) try util.holds(vt.len, most, n, ldvt);
    if (minmn == 0) return 0;
    const am: Mat(T) = .{ .ptr = a.ptr, .rows = m, .cols = n, .ld = lda };
    const scaled = auxiliary.scaleIn(T, am) catch |e| return switch (e) {
        error.NanInA => error.NanInA,
        error.InfInA => error.NoConvergence,
    };
    var sel = range;
    if (scaled.to) |t| if (sel == .values) {
        sel = .{ .values = .{ .lo = sel.values.lo * (t / scaled.anrm), .hi = sel.values.hi * (t / scaled.anrm) } };
    };
    // the tall form; a wide `A` transposed, `U` and `V` swapped and
    // conjugated after, as `svd.zig`
    const tall = m >= n;
    const at: ?Mat(T) = if (tall) null else try ops.alloc(T, allocator, n, m);
    defer if (at) |x| ops.free(T, allocator, x);
    if (at) |x| for (0..n) |j| for (0..m) |i| {
        x.at(j, i).* = am.get(i, j);
    };
    const src = at orelse am;
    const left = if (tall) want_u else want_v;
    const right = if (tall) want_v else want_u;
    const ul: ?Mat(T) = if (left) try ops.alloc(T, allocator, src.rows, most) else null;
    defer if (ul) |x| ops.free(T, allocator, x);
    const vr: ?Mat(T) = if (right) try ops.alloc(T, allocator, minmn, most) else null;
    defer if (vr) |x| ops.free(T, allocator, x);
    const count = try tallForm(allocator, io, T, sel, src, s[0..minmn], ul, vr);
    if (scaled.to) |t| auxiliary.lascl(F, false, t, scaled.anrm, .{ .ptr = s.ptr, .rows = count, .cols = 1, .ld = @max(count, 1) });
    // `U` and `V` of `A` from the tall form's
    const uf = if (tall) ul else vr;
    const vf = if (tall) vr else ul;
    if (want_u) for (0..count) |j| for (0..m) |i| {
        const x = uf.?.get(i, j);
        u[i + j * ldu] = if (tall) x else ops.conj(T, x);
    };
    if (want_v) for (0..count) |i| for (0..n) |j| {
        const x = vf.?.get(j, i);
        vt[i + j * ldvt] = if (tall) ops.conj(T, x) else x;
    };
    return count;
}

/// `gesvdx`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn gesvdxWith(cache: *ScratchCache, io: Io, comptime T: type, jobu: VectorJob, jobvt: VectorJob, range: SpectrumRange(Float(T)), m: usize, n: usize, a: []T, lda: usize, s: []Float(T), u: []T, ldu: usize, vt: []T, ldvt: usize) GesvdxError!usize {
    return gesvdx(cache.allocator(), io, T, jobu, jobvt, range, m, n, a, lda, s, u, ldu, vt, ldvt);
}

/// `gesvdx` on an `m x n` `a` with `m >= n` (destroyed): `u` (`m` rows) and
/// `v` (`n` rows), their first `count` columns the vectors.
fn tallForm(al: Allocator, io: Io, comptime T: type, range: SpectrumRange(Float(T)), a: Mat(T), s: []Float(T), u: ?Mat(T), v: ?Mat(T)) GesvdxError!usize {
    const m = a.rows;
    const n = a.cols;
    if (@as(f64, @floatFromInt(m)) / @as(f64, @floatFromInt(n)) <= svd.qr_ratio) return squareish(al, io, T, range, a, s, u, v);
    const bs = qr.blockSize(m, n);
    const h = try ops.alloc(T, al, bs, n);
    defer ops.free(T, al, h);
    _ = try qr.factor(al, io, T, a, h);
    const r = try ops.alloc(T, al, n, n);
    defer ops.free(T, al, r);
    for (0..n) |j| for (0..n) |i| {
        r.at(i, j).* = if (i <= j) a.get(i, j) else ops.zero(T);
    };
    const count = try squareish(al, io, T, range, r, s, if (u) |x| x.sub(0, 0, n, x.cols) else null, v);
    if (u) |x| {
        x.sub(n, 0, m - n, x.cols).fill(ops.zero(T));
        try hh.applySequence(al, io, T, a, h, false, x);
    }
    return count;
}

/// faer's bidiagonalization `A = Q_l B Q_rᴴ`, `B = D_l |B| D_rᴴ` with `D_l`,
/// `D_r` diagonal phases (signs, real), `|B|`'s selected pairs by `bdsvdx`,
/// then `U = Q_l D_l U_b` and `V = Q_r D_r V_b`, as `svd.zig` rebuilds them.
fn squareish(al: Allocator, io: Io, comptime T: type, range: SpectrumRange(Float(T)), a: Mat(T), s: []Float(T), u: ?Mat(T), v: ?Mat(T)) GesvdxError!usize {
    const F = Float(T);
    const m = a.rows;
    const n = a.cols;
    const bs = qr.blockSize(m, n);
    const bid = try ops.alloc(T, al, m, n);
    defer ops.free(T, al, bid);
    bid.copyFrom(a);
    const hl = try ops.alloc(T, al, bs, n);
    defer ops.free(T, al, hl);
    const hr = try ops.alloc(T, al, bs, n - 1);
    defer ops.free(T, al, hr);
    try bidiag.bidiagonalize(al, io, T, bid, hl, hr);
    const de = try al.alloc(F, 2 * n);
    defer al.free(de);
    const d = de[0..n];
    const e = de[n .. 2 * n - 1];
    const phases = try al.alloc(T, 2 * n);
    defer al.free(phases);
    const dl = phases[0..n];
    const dr = phases[n..];
    var drv = ops.one(T);
    for (0..n) |i| {
        dr[i] = drv;
        const x = ops.mul(T, bid.get(i, i), drv);
        dl[i] = if (comptime isComplex(T)) ops.normalized(T, x) else ops.one(T);
        d[i] = if (comptime isComplex(T)) ops.abs(T, x) else x;
        if (i + 1 < n) {
            const y = ops.mul(T, ops.conj(T, dl[i]), bid.get(i, i + 1));
            if (comptime isComplex(T)) {
                drv = ops.conj(T, ops.normalized(T, y));
                e[i] = ops.abs(T, y);
            } else e[i] = y;
        }
    }
    const want = u != null or v != null;
    const ldz = 2 * n;
    const z = try al.alloc(F, if (want) ldz * (n + 1) else 0);
    defer al.free(z);
    const count = golub_kahan.bdsvdx(al, io, F, .u, if (want) .compute else .none, range, n, d, e, s, z, ldz) catch |err| switch (err) {
        // checked by `gesvdx`, or sized here
        error.EmptyInterval, error.NegativeBound, error.IndexOutOfRange, error.UnsupportedUplo, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
        else => |x| return x,
    };
    if (u) |x| {
        x.fill(ops.zero(T));
        for (0..count) |j| for (0..n) |i| {
            x.at(i, j).* = ops.mulReal(T, dl[i], z[i + j * ldz]);
        };
        try hh.applySequence(al, io, T, bid, hl, false, x);
    }
    if (v) |x| {
        x.fill(ops.zero(T));
        for (0..count) |j| for (0..n) |i| {
            x.at(i, j).* = ops.mulReal(T, dr[i], z[n + i + j * ldz]);
        };
        for (1..n) |j| for (0..j) |i| {
            bid.at(j, i).* = bid.get(i, j);
        };
        if (n > 1) try hh.applySequence(al, io, T, bid.sub(1, 0, n - 1, n - 1), hr, true, x.sub(1, 0, n - 1, x.cols));
    }
    return count;
}
