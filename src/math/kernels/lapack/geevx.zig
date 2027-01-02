//! `?GEEVX`: `geev` with a choice of balancing, the balanced matrix's
//! 1-norm and condition numbers of the eigenvalues and right eigenvectors,
//! Reference-LAPACK 3.12.0's arguments and steps (`lapack-netlib/SRC/
//! dgeevx.f`, `zgeevx.f`, OpenBLAS v0.3.34-317; modified BSD) over `geev`'s
//! own pipeline (`evd.zig`'s `general`) and `trsna` (#992).

const std = @import("std");
const rstd = @import("rstd");
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const balance = @import("balance.zig");
const evd = @import("evd.zig");
const schur = @import("schur.zig");
const trsna_condition = @import("trsna.zig");
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Float = ops.Float;
const isComplex = ops.isComplex;
const Eigenvalues = schur.Eigenvalues;
const VectorJob = interface.VectorJob;
const Balancing = balance.Balancing;

/// What `geevx` found besides the eigenpairs: `gebal`'s block `lo..hi`
/// (0-based, `hi` past the end) and the balanced matrix's 1-norm (`ABNRM`).
pub fn Balanced(comptime F: type) type {
    return struct { lo: usize, hi: usize, abnrm: F };
}

/// What `geevx` returns: `geev`'s, and `MissingVectors` for `rconde`
/// without both `jobvl` and `jobvr` `.compute` (the reference's `INFO =
/// -1`); `scale`, `rconde` or `rcondv` under `n` is `SliceTooShort`.
pub const GeevxError = evd.GeevError || error{MissingVectors};

/// `?GEEVX` (`dgeevx.f`, `zgeevx.f`): `geev`'s eigenvalues and vectors of
/// the `n x n` `A`, balanced by `job` (`gebal`'s, its `scale` into `scale`)
/// rather than always both, and with `rconde` the eigenvalues' reciprocal
/// condition numbers and with `rcondv` the right eigenvectors' (`SENSE`
/// `E`, `V` or both; `trsna` on the Schur form). Returns the block and
/// `ABNRM`. `NoConvergence` writes `unconverged` as `geev`.
pub fn geevx(allocator: Allocator, io: Io, comptime T: type, job: Balancing, jobvl: VectorJob, jobvr: VectorJob, n: usize, a: []T, lda: usize, w: Eigenvalues(T), vl: []T, ldvl: usize, vr: []T, ldvr: usize, scale: []Float(T), rconde: ?[]Float(T), rcondv: ?[]Float(T), unconverged: ?*usize) GeevxError!Balanced(Float(T)) {
    comptime ops.requireFloat(T, "geevx");
    const F = Float(T);
    try util.holds(a.len, n, n, lda);
    try schur.eigenvaluesHold(T, w, n);
    const left = jobvl == .compute;
    const right = jobvr == .compute;
    if (left) try util.holds(vl.len, n, n, ldvl);
    if (right) try util.holds(vr.len, n, n, ldvr);
    if (scale.len < n) return error.SliceTooShort;
    if (rconde) |x| {
        if (!(left and right)) return error.MissingVectors;
        if (x.len < n) return error.SliceTooShort;
    }
    if (rcondv) |x| if (x.len < n) return error.SliceTooShort;
    if (n == 0) return .{ .lo = 0, .hi = 0, .abnrm = 0 };
    const am: Mat(T) = .{ .ptr = a.ptr, .rows = n, .cols = n, .ld = lda };
    // `dgeevx.f`: the scale into [SMLNUM, BIGNUM], as `geev`
    const scaled = auxiliary.scaleIn(T, am) catch |e| switch (e) {
        error.NanInA => return error.NanInA,
        error.InfInA => {
            if (unconverged) |c| c.* = n;
            return error.NoConvergence;
        },
    };
    const bal = balance.gebal(io, T, job, n, a, lda, scale) catch |e| switch (e) {
        error.Canceled => |x| return x,
        // checked above: no NaN, and the arguments
        else => unreachable,
    };
    var abnrm: F = 0;
    for (0..n) |j| {
        var sum: F = 0;
        for (am.col(j)[0..n]) |x| sum += ops.abs(T, x);
        abnrm = @max(abnrm, sum);
    }
    if (scaled.to) |t| auxiliary.lascl(F, false, t, scaled.anrm, .{ .ptr = @ptrCast(&abnrm), .rows = 1, .cols = 1, .ld = 1 });
    const ul: ?Mat(T) = if (left) Mat(T){ .ptr = vl.ptr, .rows = n, .cols = n, .ld = ldvl } else null;
    const ur: ?Mat(T) = if (right) Mat(T){ .ptr = vr.ptr, .rows = n, .cols = n, .ld = ldvr } else null;
    var info: usize = 0;
    // `rcondv` needs the Schur form, vectors or not (`DHSEQR` job `S`)
    const schur_form = rcondv != null;
    const res = if (comptime isComplex(T))
        evd.general(allocator, io, T, am, w[0..n], null, ul, ur, schur_form, &info)
    else
        evd.general(allocator, io, T, am, w.re[0..n], w.im[0..n], ul, ur, schur_form, &info);
    res catch |e| if (e != error.NoConvergence) return e;
    if (scaled.to) |t| {
        const ws = if (comptime isComplex(T)) [_][*]T{w.ptr} else [_][*]T{ w.re.ptr, w.im.ptr };
        for (ws) |x| auxiliary.lascl(T, false, t, scaled.anrm, .{ .ptr = x + info, .rows = n - info, .cols = 1, .ld = n });
    }
    res catch |e| {
        if (unconverged) |c| c.* = info;
        return e;
    };
    // the condition numbers on the Schur form and the vectors before
    // `gebak` (orthogonally similar, so the same numbers)
    if (rconde != null or rcondv != null) {
        const tj: trsna_condition.TrsnaJob = if (rconde == null) .eigenvectors else if (rcondv == null) .eigenvalues else .both;
        var none: [1]F = undefined;
        _ = trsna_condition.trsna(allocator, io, T, tj, null, n, a, lda, vl, ldvl, vr, ldvr, rconde orelse &none, rcondv orelse &none) catch |e| switch (e) {
            error.OutOfMemory, error.Canceled => |x| return x,
            // checked above
            error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
        };
        if (rcondv) |x| if (scaled.to) |t| auxiliary.lascl(F, false, t, scaled.anrm, .{ .ptr = x.ptr, .rows = n, .cols = 1, .ld = n });
    }
    for ([_]?Mat(T){ ul, ur }, [_]bool{ true, false }) |mo, is_left| if (mo) |x| {
        try balance.backJob(io, T, job, if (is_left) .l else .r, n, bal.lo, bal.hi, scale.ptr, n, x.ptr, x.ld);
        evd.normalizeVectors(io, T, x, if (comptime isComplex(T)) null else w.im.ptr);
    };
    return .{ .lo = bal.lo, .hi = bal.hi, .abnrm = abnrm };
}

/// `geevx`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn geevxWith(cache: *ScratchCache, io: Io, comptime T: type, job: Balancing, jobvl: VectorJob, jobvr: VectorJob, n: usize, a: []T, lda: usize, w: Eigenvalues(T), vl: []T, ldvl: usize, vr: []T, ldvr: usize, scale: []Float(T), rconde: ?[]Float(T), rcondv: ?[]Float(T), unconverged: ?*usize) GeevxError!Balanced(Float(T)) {
    return geevx(cache.allocator(), io, T, job, jobvl, jobvr, n, a, lda, w, vl, ldvl, vr, ldvr, scale, rconde, rcondv, unconverged);
}
