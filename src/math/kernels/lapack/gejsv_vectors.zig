//! `gejsv`'s routes after the pivoted QR (#1026, #1029): values only, right
//! vectors only, left only, and both, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dgejsv.f`, `zgejsv.f`, OpenBLAS v0.3.34-794-gdbf2c24c9;
//! modified BSD). The complex form conjugates what it transposes, takes
//! `Q`'s conjugate transposes, perturbs by real constants and has
//! `JOBV = 'J'` without `U`. Indices are the reference's, 1-based, through
//! `View`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const blas = @import("blas_calls.zig");
const qr = @import("qr.zig");
const lq = @import("lq.zig");
const qr_pivot = @import("qr_pivot.zig");
const condition = @import("condition_estimates.zig");
const jacobi = @import("gesvj.zig");
const driver = @import("gejsv.zig");
const helpers = @import("gejsv_helpers.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Error = ops.Error;
const Float = types.Float;
const isComplex = types.isComplex;

/// `gesvj`'s scale and rank, `WORK(1)` and `IDNINT(WORK(2))`.
pub fn Svj(comptime F: type) type {
    return struct { scale: F, rank: usize };
}

/// The state `dgejsv.f` carries from its pivoted QR into the routes.
pub fn Context(comptime T: type) type {
    const F = Float(T);
    const complex = isComplex(T);
    const h = helpers.Steps(T);
    // `Q`'s transpose, conjugated for a complex `T`
    const qt: ops.Trans = if (complex) .c else .t;
    return struct {
        allocator: Allocator,
        io: Io,
        m: usize,
        n: usize,
        n1: usize,
        nr: usize,
        a: []T,
        lda: usize,
        sva: []F,
        u: []T,
        ldu: usize,
        v: []T,
        ldv: usize,
        /// `geqp3`'s `tau` (`WORK(1 .. N)`).
        tau: []T,
        /// `geqp3`'s pivots, 0-based.
        jpvt: []usize,
        /// The row swaps, 1-based, for `rowpiv`.
        rowp: []usize,
        rowpiv: bool,
        transp: bool,
        almort: bool,
        l2pert: bool,
        epsln: F,
        small: F,

        const Self = @This();
        const View = driver.View(T);

        fn mat(x: []T, ld: usize) View {
            return .{ .a = x, .ld = ld };
        }

        /// `gesvj` with the reference's jobs; its errors are the allocator's
        /// and cancellation for the shapes passed here.
        fn svj(c: Self, shape: jacobi.MatrixShape, jobu: jacobi.LeftJob(F), jobv: jacobi.RotationJob, m: usize, n: usize, a: []T, lda: usize, mv: usize, v: []T, ldv: usize) Error!Svj(F) {
            const r = jacobi.gesvj(c.allocator, c.io, T, shape, jobu, jobv, m, n, a, lda, c.sva, mv, v, ldv) catch |e| return ops.narrow(Error, e);
            return .{ .scale = r.scale, .rank = r.rank };
        }

        /// The reflections of `qr` (`tau`) applied from the left, `n` columns.
        fn ormqrLeft(c: Self, trans: ops.Trans, m: usize, n: usize, k: usize, a: []const T, lda: usize, tau: []const T, x: []T, ldx: usize) Error!void {
            qr.ormqr(c.allocator, c.io, T, .l, trans, m, n, k, a, lda, tau, x, ldx) catch |e| return ops.narrow(Error, e);
        }

        /// `U`'s columns past `k`: zero, the identity below (`n1` wide).
        fn padU(c: Self, k: usize) void {
            const u = mat(c.u, c.ldu);
            if (k < c.m) {
                h.fill(u, c.m - k, k, k + 1, 1, ops.zero(T));
                if (k < c.n1) {
                    h.fill(u, k, c.n1 - k, 1, k + 1, ops.zero(T));
                    h.fill(u, c.m - k, c.n1 - k, k + 1, k + 1, ops.one(T));
                }
            }
        }

        /// `V`'s rows and columns past `nr`: zero, the identity below.
        fn padV(c: Self) void {
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            if (nr < n) {
                h.fill(v, n - nr, nr, nr + 1, 1, ops.zero(T));
                h.fill(v, nr, n - nr, 1, nr + 1, ops.zero(T));
                h.fill(v, n - nr, n - nr, nr + 1, nr + 1, ops.one(T));
            }
        }

        /// `U := Q U` by `geqp3`'s `Q`.
        fn finishU(c: Self) Error!void {
            try c.ormqrLeft(.n, c.m, c.n1, c.n, c.a, c.lda, c.tau, c.u, c.ldu);
        }

        /// The row pivots undone.
        fn unpivotU(c: Self) void {
            if (c.rowpiv) driver.laswp(T, c.n1, c.u, c.ldu, c.rowp[0 .. c.m - 1], false);
        }

        /// Columns renormalized where `1 / ‖x‖` is off 1 by `sqrt(rows) eps`.
        fn renormalize(c: Self, x: View, rows: usize, cols: usize) Error!void {
            const t = @sqrt(@as(F, @floatFromInt(rows))) * c.epsln;
            for (1..cols + 1) |q| {
                const xsc = 1 / blas.nrm2(c.io, T, rows, x.col(q).ptr, 1);
                if (xsc < 1 - t or xsc > 1 + t) try blas.scal(c.io, T, rows, xsc, x.col(q).ptr, 1);
            }
        }

        /// `X(:, p) *= s(p)` for the first `cols` columns, `rows` long.
        fn scaleCols(c: Self, x: View, rows: usize, cols: usize) Error!void {
            for (1..cols + 1) |p| try blas.scal(c.io, T, rows, c.sva[p - 1], x.col(p).ptr, 1);
        }

        /// No vectors: `gesvj` on `R` (or on the second QR's `R`).
        pub fn valuesOnly(c: Self) Error!Svj(F) {
            const a = mat(c.a, c.lda);
            const n = c.n;
            const nr = c.nr;
            const xsc = c.epsln / @as(F, @floatFromInt(n));
            for (1..@min(n - 1, nr) + 1) |p| {
                h.rowToCol(a, a, p, p + 1, n - p);
                h.conjCol(a, p, p, n - p + 1);
            }
            if (complex and nr == n) h.conjCol(a, n, n, 1);
            if (!c.almort) {
                if (c.l2pert) h.perturbCols(a, n, nr, xsc, false) else h.zeroTri(a, true, nr - 1, 1, 2);
                qr.geqrf(c.allocator, c.io, T, n, nr, c.a, c.lda, c.tau) catch |e| return ops.narrow(Error, e);
                for (1..nr) |p| {
                    h.rowToCol(a, a, p, p + 1, nr - p);
                    h.conjCol(a, p, p, nr - p + 1);
                }
            }
            if (c.l2pert) h.perturbCols(a, nr, nr, xsc, false) else h.zeroTri(a, true, nr - 1, 1, 2);
            return c.svj(.lower, .none, .none, nr, nr, c.a, c.lda, n, c.v, c.ldv);
        }

        /// `V` only: `gesvj` on `Rᴴ`, or on an LQ's `L` then its `Q` back.
        pub fn rightOnly(c: Self) Error!Svj(F) {
            const a = mat(c.a, c.lda);
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            var r: Svj(F) = undefined;
            if (c.almort) {
                for (1..nr + 1) |p| {
                    h.rowToCol(a, v, p, p, n - p + 1);
                    h.conjCol(v, p, p, n - p + 1);
                }
                h.zeroTri(v, true, nr - 1, 1, 2);
                r = try c.svj(.lower, .compute, .none, n, nr, c.v, c.ldv, nr, c.a, c.lda);
            } else {
                h.zeroTri(a, false, nr - 1, 2, 1);
                lq.gelqf(c.allocator, c.io, T, nr, n, c.a, c.lda, c.tau) catch |e| return ops.narrow(Error, e);
                for (1..nr + 1) |q| for (q..nr + 1) |p| {
                    v.at(p, q).* = a.at(p, q).*;
                };
                h.zeroTri(v, true, nr - 1, 1, 2);
                const tau2 = try c.allocator.alloc(T, nr);
                defer c.allocator.free(tau2);
                qr.geqrf(c.allocator, c.io, T, nr, nr, c.v, c.ldv, tau2) catch |e| return ops.narrow(Error, e);
                for (1..nr + 1) |p| {
                    h.rowToCol(v, v, p, p, nr - p + 1);
                    h.conjCol(v, p, p, nr - p + 1);
                }
                h.zeroTri(v, true, nr - 1, 1, 2);
                r = try c.svj(.lower, .compute, .none, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                c.padV();
                lq.ormlq(c.allocator, c.io, T, .l, qt, n, n, nr, c.a, c.lda, c.tau, c.v, c.ldv) catch |e| return ops.narrow(Error, e);
            }
            // `V`'s rows by `geqp3`'s pivots: through `A` as `dgejsv.f`, by `ZLAPMR` as `zgejsv.f`
            if (complex) {
                const tmp = try c.allocator.alloc(T, n);
                defer c.allocator.free(tmp);
                h.permuteRows(v, n, n, c.jpvt, tmp);
            } else {
                for (1..n + 1) |p| for (1..n + 1) |j| {
                    a.at(c.jpvt[p - 1] + 1, j).* = v.at(p, j).*;
                };
                h.copyAll(a, v, n, n);
            }
            if (c.transp) h.copyAll(v, mat(c.u, c.ldu), n, n);
            return r;
        }

        /// `zgejsv.f`'s `JOBV = 'J'` without `U` at full rank: `gesvj` on
        /// `R`, its rotations into `V`, the pivots undone.
        pub fn accumulatedRight(c: Self) Error!Svj(F) {
            const n = c.n;
            h.zeroTri(mat(c.a, c.lda), false, n - 1, 2, 1);
            const r = try c.svj(.upper, .none, .compute, n, n, c.a, c.lda, n, c.v, c.ldv);
            const tmp = try c.allocator.alloc(T, n);
            defer c.allocator.free(tmp);
            h.permuteRows(mat(c.v, c.ldv), n, n, c.jpvt, tmp);
            return r;
        }

        /// `U` only: a QR of `Rᴴ`, `gesvj` on its `R`, then both `Q`s back.
        pub fn leftOnly(c: Self) Error!Svj(F) {
            const a = mat(c.a, c.lda);
            const u = mat(c.u, c.ldu);
            const n = c.n;
            const nr = c.nr;
            for (1..nr + 1) |p| {
                h.rowToCol(a, u, p, p, n - p + 1);
                h.conjCol(u, p, p, n - p + 1);
            }
            h.zeroTri(u, true, nr - 1, 1, 2);
            const tau2 = try c.allocator.alloc(T, nr);
            defer c.allocator.free(tau2);
            qr.geqrf(c.allocator, c.io, T, n, nr, c.u, c.ldu, tau2) catch |e| return ops.narrow(Error, e);
            for (1..nr) |p| {
                h.rowToCol(u, u, p, p + 1, nr - p);
                h.conjCol(u, p, p, n - p + 1);
            }
            h.zeroTri(u, true, nr - 1, 1, 2);
            const r = try c.svj(.lower, .compute, .none, nr, nr, c.u, c.ldu, nr, c.a, c.lda);
            c.padU(nr);
            try c.finishU();
            c.unpivotU();
            for (1..c.n1 + 1) |p| {
                const xsc = 1 / blas.nrm2(c.io, T, c.m, u.col(p).ptr, 1);
                try blas.scal(c.io, T, c.m, xsc, u.col(p).ptr, 1);
            }
            if (c.transp) h.copyAll(u, mat(c.v, c.ldv), n, n);
            return r;
        }

        /// Both: the condition-estimated route, the almost orthogonal one,
        /// or with `jracc` the rotations accumulated.
        pub fn both(c: Self, jracc: bool, out: anytype) Error!Svj(F) {
            const r = if (jracc) try c.accumulated() else if (c.almort) try c.orthogonal() else try c.estimated(out);
            if (c.transp) for (1..c.n + 1) |p| {
                try blas.swap(c.io, T, c.n, mat(c.u, c.ldu).col(p).ptr, 1, mat(c.v, c.ldv).col(p).ptr, 1);
            };
            return r;
        }

        /// `JRACC` false, `ALMORT` false: `R`'s transpose factored again by
        /// QR (or `geqp3` and LQ where it is ill conditioned), `gesvj` on the
        /// better triangle, the vectors back through the factors.
        fn estimated(c: Self, out: anytype) Error!Svj(F) {
            const al = c.allocator;
            const a = mat(c.a, c.lda);
            const u = mat(c.u, c.ldu);
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            const sq_small = @sqrt(c.small);
            for (1..nr + 1) |p| {
                h.rowToCol(a, v, p, p, n - p + 1);
                h.conjCol(v, p, p, n - p + 1);
            }
            if (c.l2pert) h.perturbCols(v, n, nr, sq_small, true) else h.zeroTri(v, true, nr - 1, 1, 2);
            // `WORK(2N + 1 ..)`: `L`'s columns normalized for `pocon`; later the second factor
            const buf = try al.alloc(T, n * nr + 2 * nr * nr + 2 * n);
            defer al.free(buf);
            const w2 = buf[0 .. n * nr];
            const w3 = buf[n * nr ..][0 .. nr * nr];
            const wsq = buf[n * nr + nr * nr ..][0 .. nr * nr];
            const tau2 = buf[n * nr + 2 * nr * nr ..][0..n];
            const tmp = buf[n * nr + 2 * nr * nr + n ..][0..n];
            const W2 = mat(w2, n);
            const L = mat(wsq, nr);
            for (1..nr + 1) |q| for (1..nr + 1) |p| {
                L.at(p, q).* = if (p >= q) v.at(p, q).* else ops.zero(T);
            };
            for (1..nr + 1) |p| {
                const s = 1 / blas.nrm2(c.io, T, nr - p + 1, L.col(p)[p - 1 ..].ptr, 1);
                try blas.scal(c.io, T, nr - p + 1, s, L.col(p)[p - 1 ..].ptr, 1);
            }
            const rc1 = condition.pocon(al, c.io, T, .l, nr, wsq, nr, 1) catch |e| return ops.narrow(Error, e);
            const condr1 = 1 / @sqrt(rc1);
            var condr2: F = undefined;
            // `zgejsv.f` takes `sqrt(sqrt(nr))`
            const nrf: F = @floatFromInt(nr);
            const cond_ok = if (complex) @sqrt(@sqrt(nrf)) else @sqrt(nrf);
            const jpvt2 = try al.alloc(usize, nr);
            defer al.free(jpvt2);
            const tau3 = try al.alloc(T, nr);
            defer al.free(tau3);
            if (condr1 < cond_ok) {
                qr.geqrf(al, c.io, T, n, nr, c.v, c.ldv, tau2) catch |e| return ops.narrow(Error, e);
                if (c.l2pert) h.perturbUpper(v, nr, sq_small / c.epsln);
                if (nr != n) h.copyAll(v, W2, n, nr);
                for (1..nr) |p| {
                    h.rowToCol(v, v, p, p + 1, nr - p);
                    h.conjCol(v, p, p, nr - p + 1);
                }
                if (complex) h.conjCol(v, nr, nr, 1);
                condr2 = condr1;
            } else {
                @memset(jpvt2, 0);
                qr_pivot.geqp3(al, c.io, T, n, nr, c.v, c.ldv, jpvt2, tau2) catch |e| return ops.narrow(Error, e);
                if (c.l2pert) h.perturbUpper(v, nr, sq_small);
                h.copyAll(v, W2, n, nr);
                if (c.l2pert) h.perturbLower(v, nr, sq_small) else h.zeroTri(v, false, nr - 1, 2, 1);
                lq.gelqf(al, c.io, T, nr, nr, c.v, c.ldv, tau3) catch |e| return ops.narrow(Error, e);
                const L3 = mat(w3, nr);
                for (1..nr + 1) |q| for (1..nr + 1) |p| {
                    L3.at(p, q).* = if (p >= q) v.at(p, q).* else ops.zero(T);
                };
                // row `p`'s first `p` entries, normalized
                for (1..nr + 1) |p| {
                    const row = w3[p - 1 ..].ptr;
                    try blas.scal(c.io, T, p, 1 / blas.nrm2(c.io, T, p, row, nr), row, nr);
                }
                const rc2 = condition.pocon(al, c.io, T, .l, nr, w3, nr, 1) catch |e| return ops.narrow(Error, e);
                condr2 = 1 / @sqrt(rc2);
                if (condr2 >= cond_ok) for (1..nr + 1) |q| for (1..q + 1) |p| {
                    W2.at(p, q).* = v.at(p, q).*;
                };
            }
            if (c.l2pert) {
                // `-sign(sqrt(small) V(q, q), V(p, q))`; complex: `-sqrt(small) V(q, q)`
                for (2..nr + 1) |q| {
                    const t = ops.mulReal(T, v.at(q, q).*, sq_small);
                    for (1..q) |p| v.at(p, q).* = ops.neg(T, if (complex) t else std.math.copysign(t, v.at(p, q).*));
                }
            } else h.zeroTri(v, true, nr - 1, 1, 2);
            out.condr1 = condr1;
            out.condr2 = condr2;

            var r: Svj(F) = undefined;
            if (condr1 < cond_ok) {
                r = try c.svj(.lower, .compute, .none, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                for (1..nr + 1) |p| for (1..nr + 1) |i| {
                    u.at(i, p).* = v.at(i, p).*;
                };
                try c.scaleCols(v, nr, nr);
                if (nr == n) {
                    try solveUpper(c, a, .n, nr, c.v, c.ldv);
                } else {
                    try solveUpper(c, W2, if (complex) .c else .t, nr, c.v, c.ldv);
                    c.padV();
                    try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
                }
            } else if (condr2 < cond_ok) {
                r = try c.svj(.lower, .compute, .none, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                for (1..nr + 1) |p| for (1..nr + 1) |i| {
                    u.at(i, p).* = v.at(i, p).*;
                };
                try c.scaleCols(u, nr, nr);
                try solveUpper(c, W2, .n, nr, c.u, c.ldu);
                h.permuteRows(u, nr, nr, jpvt2, tmp);
                c.padV();
                try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
            } else {
                r = try c.svj(.lower, .compute, .compute, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                c.padV();
                try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
                lq.ormlq(al, c.io, T, .l, qt, nr, nr, nr, w2, n, tau3, c.u, c.ldu) catch |e| return ops.narrow(Error, e);
                h.permuteRows(u, nr, nr, jpvt2, tmp);
            }
            h.permuteRows(v, n, n, c.jpvt, tmp);
            try c.renormalize(v, n, n);
            c.padU(nr);
            try c.finishU();
            try c.renormalize(u, c.m, nr);
            c.unpivotU();
            return r;
        }

        /// `JRACC` false, `ALMORT` true: `gesvj` on `R` itself, `V` by a
        /// triangular solve.
        fn orthogonal(c: Self) Error!Svj(F) {
            const al = c.allocator;
            const a = mat(c.a, c.lda);
            const u = mat(c.u, c.ldu);
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const w = try al.alloc(T, n * n);
            defer al.free(w);
            const W = mat(w, n);
            for (1..n + 1) |q| for (1..n + 1) |p| {
                W.at(p, q).* = if (p <= q) a.at(p, q).* else ops.zero(T);
            };
            if (c.l2pert) {
                // `-sign(sqrt(small) W(p, p), W(q, p))`; complex: `-sqrt(small) W(p, p)`
                const xsc = @sqrt(c.small);
                for (2..n + 1) |p| {
                    const t = ops.mulReal(T, W.at(p, p).*, xsc);
                    for (1..p) |q| W.at(p, q).* = ops.neg(T, if (complex) t else std.math.copysign(t, W.at(q, p).*));
                }
            }
            const r = try c.svj(.upper, .compute, .none, n, n, w, n, n, c.u, c.ldu);
            for (1..n + 1) |p| for (1..n + 1) |i| {
                u.at(i, p).* = W.at(i, p).*;
            };
            try c.scaleCols(W, n, n);
            try solveUpper(c, a, .n, n, w, n);
            for (1..n + 1) |p| for (1..n + 1) |j| {
                v.at(c.jpvt[p - 1] + 1, j).* = W.at(p, j).*;
            };
            try c.renormalize(v, n, n);
            c.padU(n);
            try c.finishU();
            try c.renormalize(u, c.m, c.n1);
            c.unpivotU();
            return r;
        }

        /// `JRACC` true: a QR of `Rᴴ`, `gesvj` on its `R` with the rotations
        /// accumulated in `V`, then the `Q`s back.
        fn accumulated(c: Self) Error!Svj(F) {
            const al = c.allocator;
            const a = mat(c.a, c.lda);
            const u = mat(c.u, c.ldu);
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            const xsc = @sqrt(c.small / c.epsln);
            for (1..nr + 1) |p| {
                h.rowToCol(a, v, p, p, n - p + 1);
                h.conjCol(v, p, p, n - p + 1);
            }
            if (c.l2pert) h.perturbCols(v, n, nr, xsc, true) else h.zeroTri(v, true, nr - 1, 1, 2);
            const buf = try al.alloc(T, n * nr + 2 * n);
            defer al.free(buf);
            const w2 = buf[0 .. n * nr];
            const tau2 = buf[n * nr ..][0..n];
            const tmp = buf[n * nr + n ..][0..n];
            qr.geqrf(al, c.io, T, n, nr, c.v, c.ldv, tau2) catch |e| return ops.narrow(Error, e);
            const W2 = mat(w2, n);
            for (1..nr + 1) |q| for (q..n + 1) |p| {
                W2.at(p, q).* = v.at(p, q).*;
            };
            for (1..nr + 1) |p| {
                h.rowToCol(v, u, p, p, nr - p + 1);
                h.conjCol(u, p, p, nr - p + 1);
            }
            if (c.l2pert) {
                for (2..nr + 1) |q| for (1..q) |p| {
                    const t = xsc * @min(ops.abs(T, u.at(p, p).*), ops.abs(T, u.at(q, q).*));
                    u.at(p, q).* = ops.neg(T, h.signed(t, u.at(q, p).*));
                };
            } else h.zeroTri(u, true, nr - 1, 1, 2);
            // `zgejsv.f` calls it on the lower triangle, `dgejsv.f` on the general matrix
            const r = try c.svj(if (complex) .lower else .general, .compute, .compute, nr, nr, c.u, c.ldu, n, c.v, c.ldv);
            c.padV();
            try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
            h.permuteRows(v, n, n, c.jpvt, tmp);
            try c.renormalize(v, n, n);
            c.padU(nr);
            try c.finishU();
            c.unpivotU();
            return r;
        }

        /// `?TRSM('L', 'U', op, 'N', k, k, 1, T, B)`: `B := op(T)⁻¹ B`.
        fn solveUpper(c: Self, t: View, op: blas.Op, k: usize, b: []T, ldb: usize) Error!void {
            const tm: ops.Mat(T) = .{ .ptr = t.a.ptr, .rows = k, .cols = k, .ld = t.ld };
            const bm: ops.Mat(T) = .{ .ptr = b.ptr, .rows = k, .cols = k, .ld = ldb };
            try blas.tri(c.allocator, c.io, T, true, true, op, false, ops.one(T), tm, bm);
        }
    };
}
