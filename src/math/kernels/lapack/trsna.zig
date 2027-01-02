//! `xTRSNA`: reciprocal condition numbers of selected eigenvalues and
//! eigenvectors of a Schur form, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dtrsna.f`, `ztrsna.f`, OpenBLAS v0.3.34-317; modified
//! BSD), over `trexc`, `lacn2` and `laqtr` (real) or `latrs` (complex). For
//! `geevx` (#988).

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const trexc_move = @import("trexc.zig");
const lacn2_estimate = @import("lacn2.zig");
const quasi = @import("laqtr.zig");
const latrs_solve = @import("latrs.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const lacn2 = lacn2_estimate.lacn2;

/// LAPACK's `JOB` for `trsna`: the eigenvalues' condition numbers `s`
/// (`E`), the eigenvectors' `sep` (`V`), or both (`B`).
pub const TrsnaJob = enum { eigenvalues, eigenvectors, both };

/// What `trsna` returns: a slice too short (`t` and `select` under `n`;
/// `vl`, `vr` under `n x m` and `s` under `m` for `.eigenvalues` or
/// `.both`; `sep` under `m` for `.eigenvectors` or `.both`) or a leading
/// dimension too small; the allocator's and cancellation.
pub const TrsnaError = interface.ShapeError || Allocator.Error || Io.Cancelable;

/// `?TRSNA` (`dtrsna.f`, `ztrsna.f`): for the eigenvalues of the `n x n`
/// upper triangular (real: quasi-triangular in Schur canonical form) `T`
/// that `select` picks (all for null; real: either of a pair picks both),
/// `s[k]` the reciprocal condition number of the `k`-th, from its left and
/// right eigenvectors in column `k` of `vl` and `vr` (as `trevc3` gives
/// them for the same selection; a real pair's two columns hold their real
/// and imaginary parts), and `sep[k]` an estimate of the separation of it
/// from the rest, the reciprocal condition number of its eigenvector.
/// Returns their count, the reference's `M`.
pub fn trsna(allocator: Allocator, io: Io, comptime T: type, job: TrsnaJob, select: ?[]const bool, n: usize, t: []const T, ldt: usize, vl: []const T, ldvl: usize, vr: []const T, ldvr: usize, s: []Float(T), sep: []Float(T)) TrsnaError!usize {
    comptime ops.requireFloat(T, "trsna");
    const wants = job != .eigenvectors;
    const wantsp = job != .eigenvalues;
    try util.holds(t.len, n, n, ldt);
    if (select) |sel| if (sel.len < n) return error.SliceTooShort;
    const m = count(T, n, t, ldt, select);
    if (wants) {
        try util.holds(vl.len, n, m, ldvl);
        try util.holds(vr.len, n, m, ldvr);
        if (s.len < m) return error.SliceTooShort;
    }
    if (wantsp and sep.len < m) return error.SliceTooShort;
    if (n == 0 or m == 0) return m;
    if (n == 1) {
        if (wants) s[0] = 1;
        if (wantsp) sep[0] = ops.abs(T, t[0]);
        return m;
    }
    const eps = std.math.floatEps(Float(T));
    const smlnum = std.math.floatMin(Float(T)) / eps;
    if (comptime isComplex(T)) {
        try complexLoop(allocator, io, T, wants, wantsp, select, n, t, ldt, vl, ldvl, vr, ldvr, s, sep, smlnum);
    } else try realLoop(allocator, io, T, wants, wantsp, select, n, t, ldt, vl, ldvl, vr, ldvr, s, sep, smlnum);
    return m;
}

/// `trsna`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn trsnaWith(cache: *ScratchCache, io: Io, comptime T: type, job: TrsnaJob, select: ?[]const bool, n: usize, t: []const T, ldt: usize, vl: []const T, ldvl: usize, vr: []const T, ldvr: usize, s: []Float(T), sep: []Float(T)) TrsnaError!usize {
    return trsna(cache.allocator(), io, T, job, select, n, t, ldt, vl, ldvl, vr, ldvr, s, sep);
}

/// The reference's `M`: the selected eigenvalues, a real pair counted 2.
fn count(comptime T: type, n: usize, t: []const T, ldt: usize, select: ?[]const bool) usize {
    const sel = select orelse return n;
    var m: usize = 0;
    var k: usize = 0;
    while (k < n) : (k += 1) {
        if (comptime !isComplex(T)) if (k + 1 < n and t[k + 1 + k * ldt] != 0) {
            if (sel[k] or sel[k + 1]) m += 2;
            k += 1;
            continue;
        };
        if (sel[k]) m += 1;
    }
    return m;
}

/// `dtrsna.f`'s loop over the eigenvalues (1-based `k`).
fn realLoop(al: Allocator, io: Io, comptime F: type, wants: bool, wantsp: bool, select: ?[]const bool, n: usize, t: []const F, ldt: usize, vl: []const F, ldvl: usize, vr: []const F, ldvr: usize, s: []F, sep: []F, smlnum: F) TrsnaError!void {
    const bignum = 1 / smlnum;
    const buf = try al.alloc(F, n * n + 6 * n);
    defer al.free(buf);
    const w = buf[0 .. n * n];
    const b = buf[n * n ..][0..n];
    const v = buf[n * n + n ..][0 .. 2 * n];
    const x = buf[n * n + 3 * n ..][0 .. 2 * n];
    const lwork = buf[n * n + 5 * n ..][0..n];
    var ks: usize = 0;
    var k: usize = 0;
    while (k < n) : (k += 1) {
        const pair = k + 1 < n and t[k + 1 + k * ldt] != 0;
        defer if (pair) {
            k += 1;
        };
        if (select) |sel| if (!(sel[k] or (pair and sel[k + 1]))) continue;
        defer ks += if (pair) 2 else 1;
        if (wants) {
            const r0 = vr[ks * ldvr ..].ptr;
            const l0 = vl[ks * ldvl ..].ptr;
            if (!pair) {
                const prod = try blas_calls.dot(io, F, false, n, r0, 1, l0, 1);
                const rnrm = blas_calls.nrm2(io, F, n, @constCast(r0), 1);
                const lnrm = blas_calls.nrm2(io, F, n, @constCast(l0), 1);
                s[ks] = @abs(prod) / (rnrm * lnrm);
            } else {
                const r1 = vr[(ks + 1) * ldvr ..].ptr;
                const l1 = vl[(ks + 1) * ldvl ..].ptr;
                const prod1 = (try blas_calls.dot(io, F, false, n, r0, 1, l0, 1)) + (try blas_calls.dot(io, F, false, n, r1, 1, l1, 1));
                const prod2 = (try blas_calls.dot(io, F, false, n, l0, 1, r1, 1)) - (try blas_calls.dot(io, F, false, n, l1, 1, r0, 1));
                const rnrm = std.math.hypot(blas_calls.nrm2(io, F, n, @constCast(r0), 1), blas_calls.nrm2(io, F, n, @constCast(r1), 1));
                const lnrm = std.math.hypot(blas_calls.nrm2(io, F, n, @constCast(l0), 1), blas_calls.nrm2(io, F, n, @constCast(l1), 1));
                const cond = std.math.hypot(prod1, prod2) / (rnrm * lnrm);
                s[ks] = cond;
                s[ks + 1] = cond;
            }
        }
        if (wantsp) {
            for (0..n) |j| @memcpy(w[j * n ..][0..n], t[j * ldt ..][0..n]);
            var ifst = k;
            var ilst: usize = 0;
            var scale: F = 1;
            var est: F = bignum;
            var none = [_]F{};
            const moved = if (trexc_move.trexc(io, F, .none, n, w, n, &none, 1, &ifst, &ilst)) true else |e| switch (e) {
                error.SwapRejected => false,
                error.Canceled => |c| return c,
                error.RowOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
            };
            if (moved) {
                var ctx: RealSep(F) = .{ .w = w, .n = n, .b = b, .mu = 0, .real = true, .lwork = lwork };
                if (w[1] == 0) {
                    for (1..n) |i| w[i + i * n] -= w[0];
                } else {
                    // the 2 x 2 block's `(T11 - λ)` folded into `b`, as the reference
                    const mu = @sqrt(@abs(w[n])) * @sqrt(@abs(w[1]));
                    const delta = std.math.hypot(mu, w[1]);
                    const cs = mu / delta;
                    const sn = -w[1] / delta;
                    for (2..n) |j| {
                        w[1 + j * n] *= cs;
                        w[j + j * n] -= w[0];
                    }
                    w[1 + n] = 0;
                    b[0] = 2 * mu;
                    for (1..n - 1) |i| b[i] = sn * w[(i + 1) * n];
                    ctx.mu = mu;
                    ctx.real = false;
                }
                const nn = if (ctx.real) n - 1 else 2 * (n - 1);
                est = lacn2(al, F, error{}, nn, v, x, &ctx, RealSep(F).apply) catch |e| switch (e) {
                    error.OutOfMemory => |o| return o,
                    error.SliceTooShort => unreachable,
                };
                scale = ctx.scale;
            }
            sep[ks] = scale / @max(est, smlnum);
            if (pair) sep[ks + 1] = sep[ks];
        }
    }
}

/// `dtrsna.f`'s `KASE` steps: `laqtr` on `T22 - λ` (real `λ`) or its
/// complex form (a pair), transposed for `lacn2`'s product, adjoint not.
fn RealSep(comptime F: type) type {
    return struct {
        w: []F,
        n: usize,
        b: []F,
        mu: F,
        real: bool,
        lwork: []F,
        scale: F = 1,

        fn apply(c: *@This(), adjoint: bool, x: [*]F) error{}!void {
            const m = c.n - 1;
            const len = if (c.real) m else 2 * m;
            const r = quasi.laqtr(F, !adjoint, c.real, m, c.w[1 + c.n ..], c.n, c.b, c.mu, x[0..len], c.lwork);
            c.scale = r.scale;
        }
    };
}

/// `ztrsna.f`'s loop over the eigenvalues.
fn complexLoop(al: Allocator, io: Io, comptime T: type, wants: bool, wantsp: bool, select: ?[]const bool, n: usize, t: []const T, ldt: usize, vl: []const T, ldvl: usize, vr: []const T, ldvr: usize, s: []Float(T), sep: []Float(T), smlnum: Float(T)) TrsnaError!void {
    const F = Float(T);
    const buf = try al.alloc(T, n * n + 2 * n);
    defer al.free(buf);
    const w = buf[0 .. n * n];
    const v = buf[n * n ..][0..n];
    const x = buf[n * n + n ..][0..n];
    const cnorm = try al.alloc(F, n);
    defer al.free(cnorm);
    var ks: usize = 0;
    for (0..n) |k| {
        if (select) |sel| if (!sel[k]) continue;
        defer ks += 1;
        if (wants) {
            const r0 = vr[ks * ldvr ..].ptr;
            const l0 = vl[ks * ldvl ..].ptr;
            const prod = try blas_calls.dot(io, T, true, n, r0, 1, l0, 1);
            const rnrm = blas_calls.nrm2(io, T, n, @constCast(r0), 1);
            const lnrm = blas_calls.nrm2(io, T, n, @constCast(l0), 1);
            s[ks] = ops.abs(T, prod) / (rnrm * lnrm);
        }
        if (wantsp) {
            for (0..n) |j| @memcpy(w[j * n ..][0..n], t[j * ldt ..][0..n]);
            var ifst = k;
            var ilst: usize = 0;
            var none = [_]T{};
            trexc_move.trexc(io, T, .none, n, w, n, &none, 1, &ifst, &ilst) catch |e| switch (e) {
                error.Canceled => |c| return c,
                // complex moves are never rejected; checked above
                error.SwapRejected, error.RowOutOfRange, error.SliceTooShort, error.LeadingDimensionTooSmall => unreachable,
            };
            for (1..n) |i| w[i + i * n] = ops.sub(T, w[i + i * n], w[0]);
            var ctx: ComplexSep(T) = .{ .al = al, .io = io, .w = w, .n = n, .cnorm = cnorm, .smlnum = smlnum };
            const est = lacn2(al, T, ComplexSep(T).Stop, n - 1, v, x, &ctx, ComplexSep(T).apply) catch |e| switch (e) {
                // `ztrsna.f`'s `GO TO 40`: `sep` stays 0
                error.Overflow => {
                    sep[ks] = 0;
                    continue;
                },
                error.OutOfMemory, error.Canceled => |o| return o,
                error.SliceTooShort => unreachable,
            };
            sep[ks] = 1 / @max(est, smlnum);
        }
    }
}

/// `ztrsna.f`'s `KASE` steps: `latrs` on `T22 - λ`, conjugate transposed
/// for `lacn2`'s product, adjoint not; `Overflow` where the reference gives
/// up on a scale too small.
fn ComplexSep(comptime T: type) type {
    return struct {
        al: Allocator,
        io: Io,
        w: []T,
        n: usize,
        cnorm: []Float(T),
        smlnum: Float(T),
        normin: bool = false,

        const Stop = error{Overflow} || ops.Error;

        fn apply(c: *@This(), adjoint: bool, x: [*]T) Stop!void {
            const m = c.n - 1;
            const op: types.Trans = if (adjoint) .n else .c;
            const scale = try latrs_solve.scaledSolve(c.al, c.io, T, true, op, false, c.normin, m, c.w[1 + c.n ..].ptr, c.n, x, c.cnorm.ptr);
            c.normin = true;
            if (scale != 1) {
                var xnorm: Float(T) = 0;
                for (x[0..m]) |e| xnorm = @max(xnorm, ops.abs1(T, e));
                if (scale < xnorm * c.smlnum or scale == 0) return error.Overflow;
                try latrs_solve.rscl(c.io, T, scale, .of(x[0..m]));
            }
        }
    };
}
