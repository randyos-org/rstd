//! `xGEJSV`: the preconditioned Jacobi SVD (Drmač and Veselić),
//! Reference-LAPACK 3.12.0 (`lapack-netlib/SRC/dgejsv.f`, OpenBLAS
//! v0.3.34-794-gdbf2c24c9; modified BSD), over `geqp3`, `gesvj` and the
//! QR and LQ routines (#1026): this file's scaling, pivoting, rank and
//! values-only path; `gejsv_vectors.zig`'s singular vectors. Complex as
//! `zgejsv.f` (#1029).
//! Indices are 0-based; the loops keep the reference's 1-based ones.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const strided = rstd.math.kernels.blas.strided;
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const blas = @import("blas_calls.zig");
const norm = @import("norm.zig");
const auxiliary = @import("auxiliary.zig");
const qr = @import("qr.zig");
const qr_pivot = @import("qr_pivot.zig");
const condition = @import("condition_estimates.zig");
const jacobi = @import("gesvj.zig");
const vectors = @import("gejsv_vectors.zig");
const jacobi_pair = @import("jacobi_pair.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const column = jacobi_pair.column;

/// `JOBA`: how the rank is decided and what is estimated. `.c` keeps
/// columns down to `sqrt(safmin)` (`'C'`); `.e` also estimates the scaled
/// condition number (`'E'`); `.f` and `.g` pivot rows first, `.g` with the
/// estimate (`'F'`, `'G'`); `.a` cuts at `sqrt(n) eps` relative to the
/// largest (`'A'`); `.r` cuts where the diagonal falls by `eps` (`'R'`).
pub const Accuracy = enum { c, e, f, g, a, r };

/// `JOBU`: `U`'s `n` columns (`'U'`), all `m` (`'F'`), as workspace only
/// (`'W'`), or none (`'N'`).
pub const LeftVectors = enum { thin, full, workspace, none };

/// `JOBV`: `V` (`'V'`), `V` by Jacobi rotations accumulated in `U`'s
/// space (`'J'`, with `U`), as workspace only (`'W'`), or none (`'N'`).
pub const RightVectors = enum { compute, accumulate, workspace, none };

/// What `gejsv` reports, the reference's `WORK(1..7)` and `IWORK(1..3)`:
/// the singular values are `sva * (scale_num / scale_den)`; `sconda` the
/// scaled condition number estimate (`.e`, `.g`; `-1` if not computed);
/// `condr1`, `condr2` the triangular factors' (both vectors); `entra`,
/// `entrat` the entropies of `A`'s and `Aᵀ`'s column norms (`transpose`);
/// `rank` (`NR`) the columns kept, `numrank` `gesvj`'s, `warning` set where
/// `A` was rank deficient below `safmin`, `transposed` where `JOBT` took
/// `Aᴴ` (`zgejsv.f`'s `IWORK(4)`; `U` and `V` are swapped back either way).
pub fn Preconditioned(comptime F: type) type {
    return struct { scale_num: F, scale_den: F, sconda: F = -1, condr1: F = -1, condr2: F = -1, entra: F = 0, entrat: F = 0, rank: usize, numrank: usize, warning: bool = false, transposed: bool = false };
}

/// What `gejsv` returns: `n > m` (`TooManyColumns`); real `.accumulate` without
/// `U` (`AccumulateNeedsU`); a column norm past overflow (`ColumnOverflow`,
/// `INFO = -9`); a slice too short or a leading dimension too small; and
/// the errors of the routines under it.
pub const GejsvError = error{ TooManyColumns, AccumulateNeedsU, ColumnOverflow } || interface.ShapeError || Allocator.Error || Io.Cancelable;

/// The options `dgejsv.f` takes beyond `JOBA`, `JOBU` and `JOBV`: `kill`
/// (`JOBR = 'R'`, columns below `sqrt(safmin)` dropped), `transpose`
/// (`JOBT = 'T'`, `Aᵀ` taken where its column norms' entropy is lower,
/// square `A` only), `perturb` (`JOBP = 'P'`, tiny entries perturbed for
/// graded matrices).
pub const Options = struct { kill: bool = false, transpose: bool = false, perturb: bool = false };

/// `DGEJSV` (`dgejsv.f`): the SVD `A = U Σ Vᵀ` of the `m x n` (`n <= m`)
/// `A` to high relative accuracy by `geqp3`, an optional second QR or LQ,
/// and `gesvj` on the triangular factor; `sva` the singular values (scaled
/// as the result says), `U` (`m x n`, or `m x m` for `.full`) and `V` (`n x
/// n`). `A` is overwritten.
pub fn gejsv(allocator: Allocator, io: Io, comptime T: type, joba: Accuracy, jobu: LeftVectors, jobv: RightVectors, options: Options, m: usize, n: usize, a: []T, lda: usize, sva: []Float(T), u: []T, ldu: usize, v: []T, ldv: usize) GejsvError!Preconditioned(Float(T)) {
    comptime ops.requireFloat(T, "gejsv");
    const F = Float(T);
    const complex = comptime isComplex(T);
    var lsvec = jobu == .thin or jobu == .full;
    var jracc = jobv == .accumulate;
    var rsvec = jobv == .compute or jracc;
    var rowpiv = joba == .f or joba == .g;
    var l2rank = joba == .r;
    const l2aber = joba == .a;
    const errest = joba == .e or joba == .g;
    var l2tran = options.transpose;
    var l2kill = options.kill;
    var l2pert = options.perturb;
    if (n > m) return error.TooManyColumns;
    // `zgejsv.f` takes `JOBV = 'J'` without `U`; `dgejsv.f` does not
    if (!complex and jracc and !lsvec) return error.AccumulateNeedsU;
    try util.holds(a.len, m, n, lda);
    if (sva.len < n) return error.SliceTooShort;
    var n1: usize = n;
    if (lsvec) {
        if (jobu == .full) n1 = m;
        try util.holds(u.len, m, n1, ldu);
    }
    if (rsvec) try util.holds(v.len, n, n, ldv);
    // `JOBT` may swap the two for a square `A`: each must then hold `n x n`
    if (l2tran and m == n and (lsvec or rsvec)) {
        try util.holds(u.len, n, n, ldu);
        try util.holds(v.len, n, n, ldv);
    }
    if (m == 0 or n == 0) return .{ .scale_num = 0, .scale_den = 0, .rank = 0, .numrank = 0 };

    const mf: F = @floatFromInt(m);
    const nf: F = @floatFromInt(n);
    // `DLAMCH('Epsilon')`, half `floatEps`
    const epsln = std.math.floatEps(F) / 2;
    const sfmin = std.math.floatMin(F);
    const small = sfmin / epsln;
    const big = std.math.floatMax(F);
    const A = Mat.of(a, lda);

    // the column norms, scaled by `scalem` where they would overflow
    var scalem = 1 / @sqrt(mf * nf);
    var noscal = true;
    var goscal = true;
    for (1..n + 1) |p| {
        var aapp: F = 0;
        var aaqq: F = 1;
        norm.lassq(T, strided.ConstStrided(T).of(A.col(p)[0..m]), &aapp, &aaqq);
        if (aapp > big) return error.ColumnOverflow;
        aaqq = @sqrt(aaqq);
        const tbig = if (aaqq > 1) big / aaqq else big;
        if (aapp < tbig and noscal) {
            sva[p - 1] = aapp * aaqq;
        } else {
            noscal = false;
            sva[p - 1] = aapp * (aaqq * scalem);
            if (goscal) {
                goscal = false;
                for (sva[0 .. p - 1]) |*x| x.* *= scalem;
            }
        }
    }
    if (noscal) scalem = 1;
    var aapp: F = 0;
    var aaqq = big;
    for (sva[0..n]) |x| {
        aapp = @max(aapp, x);
        if (x != 0) aaqq = @min(aaqq, x);
    }
    if (aapp == 0) {
        if (lsvec) auxiliary.laset(T, null, m, n1, ops.zero(T), ops.one(T), u, ldu) catch unreachable;
        if (rsvec) auxiliary.laset(T, null, n, n, ops.zero(T), ops.one(T), v, ldv) catch unreachable;
        var out: Preconditioned(F) = .{ .scale_num = 1, .scale_den = 1, .rank = 0, .numrank = 0 };
        if (errest) out.sconda = 1;
        if (lsvec and rsvec) {
            out.condr1 = 1;
            out.condr2 = 1;
        }
        return out;
    }
    var warning = false;
    if (aaqq <= sfmin) {
        l2rank = true;
        l2kill = true;
        warning = true;
    }

    if (n == 1) {
        if (lsvec) {
            auxiliary.lascl(T, false, sva[0], scalem, column(T, a[0..m]));
            for (0..m) |i| u[i] = a[i];
            if (n1 != n) {
                // `U`'s other columns: a QR of the one
                const tau = try allocator.alloc(T, 1);
                defer allocator.free(tau);
                qr.geqrf(allocator, io, T, m, n, u, ldu, tau) catch |e| return ops.narrow(ops.Error, e);
                qr.orgqr(allocator, io, T, m, n1, 1, u, ldu, tau) catch |e| return ops.narrow(ops.Error, e);
                for (0..m) |i| u[i] = a[i];
            }
        }
        if (rsvec) v[0] = ops.one(T);
        var tbig = big;
        if (scalem == 0) scalem = 1;
        if (scalem < 1) tbig = big * scalem;
        if (sva[0] < tbig) {
            sva[0] /= scalem;
            scalem = 1;
        }
        var out: Preconditioned(F) = .{ .scale_num = 1 / scalem, .scale_den = 1, .rank = 0, .numrank = 0 };
        if (sva[0] != 0) {
            out.rank = 1;
            out.numrank = @intFromBool(sva[0] / scalem >= sfmin);
        }
        if (errest) out.sconda = 1;
        if (lsvec and rsvec) {
            out.condr1 = 1;
            out.condr2 = 1;
        }
        return out;
    }

    // row norms for the pivoting and the transposition test
    const tau = try allocator.alloc(T, n);
    defer allocator.free(tau);
    const work = try allocator.alloc(F, 2 * m);
    defer allocator.free(work);
    // `WORK(N + 1 ..)`: `Aᵀ`'s column norms; `WORK(M + N + 1 ..)` the rows' sizes
    const rownorm = work[0..m];
    const rowsize = work[m..][0..m];
    var transp = false;
    l2tran = l2tran and m == n;
    var aatmax: F = -1;
    var aatmin = big;
    if (rowpiv or l2tran) {
        if (l2tran) {
            for (1..m + 1) |p| {
                var xsc: F = 0;
                var t: F = 1;
                norm.lassq(T, strided.ConstStrided(T).init(a[p - 1 ..], n, @intCast(lda)) catch unreachable, &xsc, &t);
                rowsize[p - 1] = xsc * scalem;
                rownorm[p - 1] = xsc * (scalem * @sqrt(t));
                aatmax = @max(aatmax, rownorm[p - 1]);
                if (rownorm[p - 1] != 0) aatmin = @min(aatmin, rownorm[p - 1]);
            }
        } else {
            for (1..m + 1) |p| {
                const j = blas.iamax(T, n, a[p - 1 ..].ptr, lda);
                rowsize[p - 1] = scalem * ops.abs(T, A.at(p, j + 1).*);
                aatmax = @max(aatmax, rowsize[p - 1]);
                aatmin = @min(aatmin, rowsize[p - 1]);
            }
        }
    }
    var entra: F = 0;
    var entrat: F = 0;
    if (l2tran) {
        // the entropies of `A`'s and `Aᵀ`'s normalized column norms
        var xsc: F = 0;
        var t: F = 1;
        norm.lassq(F, strided.ConstStrided(F).of(sva[0..n]), &xsc, &t);
        t = 1 / t;
        for (sva[0..n]) |x| {
            const b1 = (x / xsc) * (x / xsc) * t;
            if (b1 != 0) entra += b1 * @log(b1);
        }
        entra = -entra / @log(nf);
        for (rownorm) |x| {
            const b1 = (x / xsc) * (x / xsc) * t;
            if (b1 != 0) entrat += b1 * @log(b1);
        }
        entrat = -entrat / @log(mf);
        transp = entrat < entra;
        if (transp) {
            // `Aᴴ` for a complex `A`, its diagonal conjugated too
            for (1..n) |p| {
                if (complex) A.at(p, p).* = ops.conj(T, A.at(p, p).*);
                for (p + 1..n + 1) |q| {
                    const aqp = ops.conj(T, A.at(q, p).*);
                    A.at(q, p).* = ops.conj(T, A.at(p, q).*);
                    A.at(p, q).* = aqp;
                }
            }
            if (complex) A.at(n, n).* = ops.conj(T, A.at(n, n).*);
            for (0..n) |p| {
                rowsize[p] = sva[p];
                sva[p] = rownorm[p];
            }
            mem.swap(F, &aapp, &aatmax);
            mem.swap(F, &aaqq, &aatmin);
            mem.swap(bool, &lsvec, &rsvec);
            if (lsvec) n1 = n;
            rowpiv = true;
        }
    }

    // scale into range: the largest column norm to `sqrt(big / n)`
    const big1 = @sqrt(big);
    var temp1 = @sqrt(big / nf);
    auxiliary.lascl(F, false, aapp, temp1, column(F, sva[0..n]));
    aaqq = if (aaqq > aapp * sfmin) (aaqq / aapp) * temp1 else (aaqq * temp1) / aapp;
    temp1 *= scalem;
    auxiliary.lascl(T, false, aapp, temp1, .{ .ptr = a.ptr, .rows = m, .cols = n, .ld = lda });
    var uscal1 = temp1;
    var uscal2 = aapp;
    var xsc: F = undefined;
    if (l2kill) {
        xsc = @sqrt(sfmin);
    } else {
        xsc = small;
        if (aaqq < @sqrt(sfmin) and lsvec and rsvec) jracc = true;
    }
    if (aaqq < xsc) for (1..n + 1) |p| if (sva[p - 1] < xsc) {
        @memset(A.col(p)[0..m], ops.zero(T));
        sva[p - 1] = 0;
    };

    // rows by size, then the column-pivoted QR
    const iwork = try allocator.alloc(usize, 2 * n + m);
    defer allocator.free(iwork);
    const jpvt = iwork[0..n];
    const rowp = iwork[2 * n ..][0..m];
    if (rowpiv) {
        for (1..m) |p| {
            const q = blas.iamax(F, m - p + 1, rowsize[p - 1 ..].ptr, 1) + p;
            rowp[p - 1] = q;
            if (p != q) mem.swap(F, &rowsize[p - 1], &rowsize[q - 1]);
        }
        laswp(T, n, a, lda, rowp[0 .. m - 1], true);
    }
    @memset(jpvt, 0);
    qr_pivot.geqp3(allocator, io, T, m, n, a, lda, jpvt, tau) catch |e| return ops.narrow(ops.Error, e);

    // the numerical rank
    var nr: usize = 1;
    if (l2aber) {
        const t = @sqrt(nf) * epsln;
        for (2..n + 1) |p| {
            if (!(ops.abs(T, A.at(p, p).*) >= t * ops.abs(T, A.at(1, 1).*))) break;
            nr += 1;
        }
    } else if (l2rank) {
        const t = @sqrt(sfmin);
        for (2..n + 1) |p| {
            const app = ops.abs(T, A.at(p, p).*);
            if (app < epsln * ops.abs(T, A.at(p - 1, p - 1).*) or app < small or (l2kill and app < t)) break;
            nr += 1;
        }
    } else {
        const t = @sqrt(sfmin);
        for (2..n + 1) |p| {
            const app = ops.abs(T, A.at(p, p).*);
            if (app < small or (l2kill and app < t)) break;
            nr += 1;
        }
    }
    var almort = false;
    if (nr == n) {
        var maxprj: F = 1;
        for (2..n + 1) |p| maxprj = @min(maxprj, ops.abs(T, A.at(p, p).*) / sva[jpvt[p - 1]]);
        if (maxprj * maxprj >= 1 - nf * epsln) almort = true;
    }

    var out: Preconditioned(F) = .{ .scale_num = 0, .scale_den = 0, .rank = nr, .numrank = 0, .warning = warning, .entra = entra, .entrat = entrat };
    if (errest) {
        out.sconda = -1;
        if (n == nr) {
            // `R`'s columns scaled by `A`'s norms, its condition by `pocon`
            const r = try allocator.alloc(T, n * n);
            defer allocator.free(r);
            for (0..n) |j| for (0..n) |i| {
                r[i + j * n] = if (i <= j) A.at(i + 1, j + 1).* else ops.zero(T);
            };
            for (1..n + 1) |p| {
                const s = 1 / sva[jpvt[p - 1]];
                for (r[(p - 1) * n ..][0..p]) |*x| x.* = ops.mulReal(T, x.*, s);
            }
            const rcond = condition.pocon(allocator, io, T, .u, n, r, n, 1) catch |e| return ops.narrow(ops.Error, e);
            // `zgejsv.f` leaves `-1` for a zero estimate
            out.sconda = if (complex and rcond == 0) -1 else 1 / @sqrt(rcond);
        }
    }
    l2pert = l2pert and ops.abs(T, ops.div(T, A.at(1, 1).*, A.at(nr, nr).*)) > @sqrt(big1);
    const ctx: vectors.Context(T) = .{
        .allocator = allocator,
        .io = io,
        .m = m,
        .n = n,
        .n1 = n1,
        .nr = nr,
        .a = a,
        .lda = lda,
        .sva = sva,
        .u = u,
        .ldu = ldu,
        .v = v,
        .ldv = ldv,
        .tau = tau,
        .jpvt = jpvt,
        .rowp = rowp,
        .rowpiv = rowpiv,
        .transp = transp,
        .almort = almort,
        .l2pert = l2pert,
        .epsln = epsln,
        .small = small,
    };
    var scale: F = 1;
    if (!rsvec and !lsvec) {
        const r = try ctx.valuesOnly();
        scale = r.scale;
        out.numrank = r.rank;
    } else if (rsvec and !lsvec and (!jracc or !complex or nr != n)) {
        const r = try ctx.rightOnly();
        scale = r.scale;
        out.numrank = r.rank;
    } else if (complex and jracc and !lsvec) {
        // `zgejsv.f`'s `JOBV = 'J'` without `U`, full rank: `gesvj` on `R`
        const r = try ctx.accumulatedRight();
        scale = r.scale;
        out.numrank = r.rank;
    } else if (lsvec and !rsvec) {
        const r = try ctx.leftOnly();
        scale = r.scale;
        out.numrank = r.rank;
    } else {
        const r = try ctx.both(jracc, &out);
        scale = r.scale;
        out.numrank = r.rank;
    }

    // the scale folded into `sva` where that is safe
    if (uscal2 <= (big / sva[0]) * uscal1) {
        auxiliary.lascl(F, false, uscal1, uscal2, column(F, sva[0..nr]));
        uscal1 = 1;
        uscal2 = 1;
    }
    if (nr < n) @memset(sva[nr..n], 0);
    out.scale_num = uscal2 * scale;
    out.scale_den = uscal1;
    out.transposed = transp;
    return out;
}

/// `gejsv`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn gejsvWith(cache: *ScratchCache, io: Io, comptime T: type, joba: Accuracy, jobu: LeftVectors, jobv: RightVectors, options: Options, m: usize, n: usize, a: []T, lda: usize, sva: []Float(T), u: []T, ldu: usize, v: []T, ldv: usize) GejsvError!Preconditioned(Float(T)) {
    return gejsv(cache.allocator(), io, T, joba, jobu, jobv, options, m, n, a, lda, sva, u, ldu, v, ldv);
}

/// `DLASWP` on `n` columns: rows `p` and `piv[p]` swapped in turn
/// (1-based pivots), forward or, with `!forward`, in reverse.
pub fn laswp(comptime F: type, n: usize, a: []F, lda: usize, piv: []const usize, forward: bool) void {
    const k = piv.len;
    for (0..k) |t| {
        const p = if (forward) t else k - 1 - t;
        const q = piv[p] - 1;
        if (q != p) for (0..n) |j| mem.swap(F, &a[p + j * lda], &a[q + j * lda]);
    }
}

/// A column-major matrix with 1-based accessors, as the reference indexes.
pub const Mat = struct {
    pub fn of(a: anytype, ld: usize) View(@TypeOf(a[0])) {
        return .{ .a = a, .ld = ld };
    }
};

pub fn View(comptime F: type) type {
    return struct {
        a: []F,
        ld: usize,
        pub fn at(s: @This(), i: usize, j: usize) *F {
            return &s.a[(i - 1) + (j - 1) * s.ld];
        }
        pub fn col(s: @This(), j: usize) []F {
            return s.a[(j - 1) * s.ld ..];
        }
    };
}
