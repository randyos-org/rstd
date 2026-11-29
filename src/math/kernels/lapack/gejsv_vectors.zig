//! `gejsv`'s four routes after the pivoted QR (#1026): values only, right
//! vectors only, left only, and both, Reference-LAPACK 3.12.0
//! (`lapack-netlib/SRC/dgejsv.f`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified
//! BSD). Indices are the reference's, 1-based, through `View`.

const std = @import("std");
const ops = @import("ops.zig");
const blas = @import("blas_calls.zig");
const auxiliary = @import("auxiliary.zig");
const qr = @import("qr.zig");
const lq = @import("lq.zig");
const qr_pivot = @import("qr_pivot.zig");
const condition = @import("condition_estimates.zig");
const jacobi = @import("gesvj.zig");
const driver = @import("gejsv.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Error = ops.Error;

/// `gesvj`'s scale and rank, `WORK(1)` and `IDNINT(WORK(2))`.
pub fn Svj(comptime F: type) type {
    return struct { scale: F, rank: usize };
}

/// The state `dgejsv.f` carries from its pivoted QR into the routes.
pub fn Context(comptime F: type) type {
    return struct {
        allocator: Allocator,
        io: Io,
        m: usize,
        n: usize,
        n1: usize,
        nr: usize,
        a: []F,
        lda: usize,
        sva: []F,
        u: []F,
        ldu: usize,
        v: []F,
        ldv: usize,
        /// `geqp3`'s `tau` (`WORK(1 .. N)`).
        tau: []F,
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
        const View = driver.View(F);

        fn mat(x: []F, ld: usize) View {
            return .{ .a = x, .ld = ld };
        }

        /// `gesvj` with the reference's jobs; its errors are the allocator's
        /// and cancellation for the shapes passed here.
        fn svj(c: Self, shape: jacobi.MatrixShape, jobu: jacobi.LeftJob(F), jobv: jacobi.RotationJob, m: usize, n: usize, a: []F, lda: usize, mv: usize, v: []F, ldv: usize) Error!Svj(F) {
            const r = jacobi.gesvj(c.allocator, c.io, F, shape, jobu, jobv, m, n, a, lda, c.sva, mv, v, ldv) catch |e| return ops.narrow(Error, e);
            return .{ .scale = r.scale, .rank = r.rank };
        }

        /// `DCOPY(len, X(i, j), LDX, Y(j, i), 1)`: row `i` of `X` from column
        /// `j` into column `i` of `Y` from row `j`.
        fn rowToCol(x: View, y: View, i: usize, j: usize, len: usize) void {
            for (0..len) |k| y.at(j + k, i).* = x.at(i, j + k).*;
        }

        /// `DLASET(uplo, k, k, 0, 0, X(i, j))`.
        fn zeroTri(x: View, upper: bool, k: usize, i: usize, j: usize) void {
            for (0..k) |c| for (0..k) |r| {
                if ((upper and r <= c) or (!upper and r >= c)) x.at(i + r, j + c).* = 0;
            };
        }

        /// `DLASET('A', rows, cols, 0, diag, X(i, j))`.
        fn fill(x: View, rows: usize, cols: usize, i: usize, j: usize, diag: F) void {
            for (0..cols) |c| for (0..rows) |r| {
                x.at(i + r, j + c).* = if (r == c) diag else 0;
            };
        }

        /// `X(:, q)`'s rows permuted by `piv` (0-based), `X(piv(p), q) := X(p, q)`.
        fn permuteRows(x: View, rows: usize, cols: usize, piv: []const usize, tmp: []F) void {
            for (1..cols + 1) |q| {
                for (1..rows + 1) |p| tmp[piv[p - 1]] = x.at(p, q).*;
                for (1..rows + 1) |p| x.at(p, q).* = tmp[p - 1];
            }
        }

        /// `x(p, q) := sign(t, x(p, q))` where `dgejsv.f` perturbs (`p > q`
        /// and `|x| <= t`, or `p < q`), the strictly upper ones negated with `neg`.
        fn perturbCols(x: View, rows: usize, nr: usize, xsc: F, neg: bool) void {
            for (1..nr + 1) |q| {
                const t = xsc * @abs(x.at(q, q).*);
                for (1..rows + 1) |p| {
                    const e = x.at(p, q);
                    if ((p > q and @abs(e.*) <= t) or p < q) e.* = std.math.copysign(t, e.*);
                    if (neg and p < q) e.* = -e.*;
                }
            }
        }

        /// The reflections of `qr` (`tau`) applied from the left, `n` columns.
        fn ormqrLeft(c: Self, trans: ops.Trans, m: usize, n: usize, k: usize, a: []const F, lda: usize, tau: []const F, x: []F, ldx: usize) Error!void {
            qr.ormqr(c.allocator, c.io, F, .l, trans, m, n, k, a, lda, tau, x, ldx) catch |e| return ops.narrow(Error, e);
        }

        /// `U`'s columns past `nr`: zero, the identity below (`n1` wide).
        fn padU(c: Self, k: usize) void {
            const u = mat(c.u, c.ldu);
            if (k < c.m) {
                fill(u, c.m - k, k, k + 1, 1, 0);
                if (k < c.n1) {
                    fill(u, k, c.n1 - k, 1, k + 1, 0);
                    fill(u, c.m - k, c.n1 - k, k + 1, k + 1, 1);
                }
            }
        }

        /// `V`'s rows and columns past `nr`: zero, the identity below.
        fn padV(c: Self) void {
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            if (nr < n) {
                fill(v, n - nr, nr, nr + 1, 1, 0);
                fill(v, nr, n - nr, 1, nr + 1, 0);
                fill(v, n - nr, n - nr, nr + 1, nr + 1, 1);
            }
        }

        /// `U := Q U` by `geqp3`'s `Q`, then the row pivots undone.
        fn finishU(c: Self) Error!void {
            try c.ormqrLeft(.n, c.m, c.n1, c.n, c.a, c.lda, c.tau, c.u, c.ldu);
        }

        fn unpivotU(c: Self) void {
            if (c.rowpiv) driver.laswp(F, c.n1, c.u, c.ldu, c.rowp[0 .. c.m - 1], false);
        }

        /// Columns renormalized where `1 / ‖x‖` is off 1 by `sqrt(rows) eps`.
        fn renormalize(c: Self, x: View, rows: usize, cols: usize) Error!void {
            const t = @sqrt(@as(F, @floatFromInt(rows))) * c.epsln;
            for (1..cols + 1) |q| {
                const xsc = 1 / blas.nrm2(c.io, F, rows, x.col(q).ptr, 1);
                if (xsc < 1 - t or xsc > 1 + t) try blas.scal(c.io, F, rows, xsc, x.col(q).ptr, 1);
            }
        }

        /// No vectors: `gesvj` on `R` (or on the second QR's `R`).
        pub fn valuesOnly(c: Self) Error!Svj(F) {
            const a = mat(c.a, c.lda);
            const n = c.n;
            const nr = c.nr;
            for (1..@min(n - 1, nr) + 1) |p| rowToCol(a, a, p, p + 1, n - p);
            if (!c.almort) {
                if (c.l2pert) perturbCols(a, n, nr, c.epsln / @as(F, @floatFromInt(n)), false) else zeroTri(a, true, nr - 1, 1, 2);
                qr.geqrf(c.allocator, c.io, F, n, nr, c.a, c.lda, c.tau) catch |e| return ops.narrow(Error, e);
                for (1..nr) |p| rowToCol(a, a, p, p + 1, nr - p);
            }
            if (c.l2pert) perturbCols(a, nr, nr, c.epsln / @as(F, @floatFromInt(n)), false) else zeroTri(a, true, nr - 1, 1, 2);
            return c.svj(.lower, .none, .none, nr, nr, c.a, c.lda, n, c.v, c.ldv);
        }

        /// `V` only: `gesvj` on `Rᵀ`, or on an LQ's `L` then its `Q` back.
        pub fn rightOnly(c: Self) Error!Svj(F) {
            const a = mat(c.a, c.lda);
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            var r: Svj(F) = undefined;
            if (c.almort) {
                for (1..nr + 1) |p| rowToCol(a, v, p, p, n - p + 1);
                zeroTri(v, true, nr - 1, 1, 2);
                r = try c.svj(.lower, .compute, .none, n, nr, c.v, c.ldv, nr, c.a, c.lda);
            } else {
                zeroTri(a, false, nr - 1, 2, 1);
                lq.gelqf(c.allocator, c.io, F, nr, n, c.a, c.lda, c.tau) catch |e| return ops.narrow(Error, e);
                for (1..nr + 1) |q| for (q..nr + 1) |p| {
                    v.at(p, q).* = a.at(p, q).*;
                };
                zeroTri(v, true, nr - 1, 1, 2);
                const tau2 = try c.allocator.alloc(F, nr);
                defer c.allocator.free(tau2);
                qr.geqrf(c.allocator, c.io, F, nr, nr, c.v, c.ldv, tau2) catch |e| return ops.narrow(Error, e);
                for (1..nr + 1) |p| rowToCol(v, v, p, p, nr - p + 1);
                zeroTri(v, true, nr - 1, 1, 2);
                r = try c.svj(.lower, .compute, .none, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                c.padV();
                lq.ormlq(c.allocator, c.io, F, .l, .t, n, n, nr, c.a, c.lda, c.tau, c.v, c.ldv) catch |e| return ops.narrow(Error, e);
            }
            // `V`'s rows by `geqp3`'s pivots, through `A`
            for (1..n + 1) |p| for (1..n + 1) |j| {
                a.at(c.jpvt[p - 1] + 1, j).* = v.at(p, j).*;
            };
            for (1..n + 1) |j| for (1..n + 1) |i| {
                v.at(i, j).* = a.at(i, j).*;
            };
            if (c.transp) for (1..n + 1) |j| for (1..n + 1) |i| {
                mat(c.u, c.ldu).at(i, j).* = v.at(i, j).*;
            };
            return r;
        }

        /// `U` only: a QR of `Rᵀ`, `gesvj` on its `R`, then both `Q`s back.
        pub fn leftOnly(c: Self) Error!Svj(F) {
            const a = mat(c.a, c.lda);
            const u = mat(c.u, c.ldu);
            const n = c.n;
            const nr = c.nr;
            for (1..nr + 1) |p| rowToCol(a, u, p, p, n - p + 1);
            zeroTri(u, true, nr - 1, 1, 2);
            const tau2 = try c.allocator.alloc(F, nr);
            defer c.allocator.free(tau2);
            qr.geqrf(c.allocator, c.io, F, n, nr, c.u, c.ldu, tau2) catch |e| return ops.narrow(Error, e);
            for (1..nr) |p| rowToCol(u, u, p, p + 1, nr - p);
            zeroTri(u, true, nr - 1, 1, 2);
            const r = try c.svj(.lower, .compute, .none, nr, nr, c.u, c.ldu, nr, c.a, c.lda);
            c.padU(nr);
            try c.finishU();
            c.unpivotU();
            for (1..c.n1 + 1) |p| {
                const xsc = 1 / blas.nrm2(c.io, F, c.m, u.col(p).ptr, 1);
                try blas.scal(c.io, F, c.m, xsc, u.col(p).ptr, 1);
            }
            if (c.transp) for (1..n + 1) |j| for (1..n + 1) |i| {
                mat(c.v, c.ldv).at(i, j).* = u.at(i, j).*;
            };
            return r;
        }

        /// Both: the condition-estimated route, the almost orthogonal one,
        /// or with `jracc` the rotations accumulated.
        pub fn both(c: Self, jracc: bool, out: anytype) Error!Svj(F) {
            const r = if (jracc) try c.accumulated() else if (c.almort) try c.orthogonal() else try c.estimated(out);
            if (c.transp) for (1..c.n + 1) |p| {
                try blas.swap(c.io, F, c.n, mat(c.u, c.ldu).col(p).ptr, 1, mat(c.v, c.ldv).col(p).ptr, 1);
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
            for (1..nr + 1) |p| rowToCol(a, v, p, p, n - p + 1);
            if (c.l2pert) perturbCols(v, n, nr, sq_small, true) else zeroTri(v, true, nr - 1, 1, 2);
            // `WORK(2N + 1 ..)`: `L`'s columns normalized for `pocon`; later the second factor
            const buf = try al.alloc(F, n * nr + 2 * nr * nr + 2 * n);
            defer al.free(buf);
            const w2 = buf[0 .. n * nr];
            const w3 = buf[n * nr ..][0 .. nr * nr];
            const wsq = buf[n * nr + nr * nr ..][0 .. nr * nr];
            const tau2 = buf[n * nr + 2 * nr * nr ..][0..n];
            const tmp = buf[n * nr + 2 * nr * nr + n ..][0..n];
            const W2 = mat(w2, n);
            const L = mat(wsq, nr);
            for (1..nr + 1) |q| for (1..nr + 1) |p| {
                L.at(p, q).* = if (p >= q) v.at(p, q).* else 0;
            };
            for (1..nr + 1) |p| {
                const s = 1 / blas.nrm2(c.io, F, nr - p + 1, L.col(p)[p - 1 ..].ptr, 1);
                try blas.scal(c.io, F, nr - p + 1, s, L.col(p)[p - 1 ..].ptr, 1);
            }
            const rc1 = condition.pocon(al, c.io, F, .l, nr, wsq, nr, 1) catch |e| return ops.narrow(Error, e);
            const condr1 = 1 / @sqrt(rc1);
            var condr2: F = undefined;
            const cond_ok = @sqrt(@as(F, @floatFromInt(nr)));
            const jpvt2 = try al.alloc(usize, nr);
            defer al.free(jpvt2);
            const tau3 = try al.alloc(F, nr);
            defer al.free(tau3);
            if (condr1 < cond_ok) {
                qr.geqrf(al, c.io, F, n, nr, c.v, c.ldv, tau2) catch |e| return ops.narrow(Error, e);
                if (c.l2pert) perturbUpper(v, nr, sq_small / c.epsln);
                if (nr != n) copyAll(v, W2, n, nr);
                for (1..nr) |p| rowToCol(v, v, p, p + 1, nr - p);
                condr2 = condr1;
            } else {
                @memset(jpvt2, 0);
                qr_pivot.geqp3(al, c.io, F, n, nr, c.v, c.ldv, jpvt2, tau2) catch |e| return ops.narrow(Error, e);
                if (c.l2pert) perturbUpper(v, nr, sq_small);
                copyAll(v, W2, n, nr);
                if (c.l2pert) {
                    for (2..nr + 1) |p| for (1..p) |q| {
                        const t = sq_small * @min(@abs(v.at(p, p).*), @abs(v.at(q, q).*));
                        v.at(p, q).* = -std.math.copysign(t, v.at(q, p).*);
                    };
                } else zeroTri(v, false, nr - 1, 2, 1);
                lq.gelqf(al, c.io, F, nr, nr, c.v, c.ldv, tau3) catch |e| return ops.narrow(Error, e);
                const L3 = mat(w3, nr);
                for (1..nr + 1) |q| for (1..nr + 1) |p| {
                    L3.at(p, q).* = if (p >= q) v.at(p, q).* else 0;
                };
                // row `p`'s first `p` entries, normalized
                for (1..nr + 1) |p| {
                    const row = w3[p - 1 ..].ptr;
                    try blas.scal(c.io, F, p, 1 / blas.nrm2(c.io, F, p, row, nr), row, nr);
                }
                const rc2 = condition.pocon(al, c.io, F, .l, nr, w3, nr, 1) catch |e| return ops.narrow(Error, e);
                condr2 = 1 / @sqrt(rc2);
                if (condr2 >= cond_ok) for (1..nr + 1) |q| for (1..q + 1) |p| {
                    W2.at(p, q).* = v.at(p, q).*;
                };
            }
            if (c.l2pert) {
                for (2..nr + 1) |q| {
                    const t = sq_small * v.at(q, q).*;
                    for (1..q) |p| v.at(p, q).* = -std.math.copysign(t, v.at(p, q).*);
                }
            } else zeroTri(v, true, nr - 1, 1, 2);
            out.condr1 = condr1;
            out.condr2 = condr2;

            var r: Svj(F) = undefined;
            if (condr1 < cond_ok) {
                r = try c.svj(.lower, .compute, .none, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                for (1..nr + 1) |p| {
                    for (1..nr + 1) |i| u.at(i, p).* = v.at(i, p).*;
                    try blas.scal(c.io, F, nr, c.sva[p - 1], v.col(p).ptr, 1);
                }
                if (nr == n) {
                    try solveUpper(c, a, .n, nr, c.v, c.ldv);
                } else {
                    try solveUpper(c, W2, .t, nr, c.v, c.ldv);
                    c.padV();
                    try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
                }
            } else if (condr2 < cond_ok) {
                r = try c.svj(.lower, .compute, .none, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                for (1..nr + 1) |p| {
                    for (1..nr + 1) |i| u.at(i, p).* = v.at(i, p).*;
                    try blas.scal(c.io, F, nr, c.sva[p - 1], u.col(p).ptr, 1);
                }
                try solveUpper(c, W2, .n, nr, c.u, c.ldu);
                permuteRows(u, nr, nr, jpvt2, tmp);
                c.padV();
                try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
            } else {
                r = try c.svj(.lower, .compute, .compute, nr, nr, c.v, c.ldv, nr, c.u, c.ldu);
                c.padV();
                try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
                lq.ormlq(al, c.io, F, .l, .t, nr, nr, nr, w2, n, tau3, c.u, c.ldu) catch |e| return ops.narrow(Error, e);
                permuteRows(u, nr, nr, jpvt2, tmp);
            }
            permuteRows(v, n, n, c.jpvt, tmp);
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
            const w = try al.alloc(F, n * n);
            defer al.free(w);
            const W = mat(w, n);
            for (1..n + 1) |q| for (1..n + 1) |p| {
                W.at(p, q).* = if (p <= q) a.at(p, q).* else 0;
            };
            if (c.l2pert) {
                const xsc = @sqrt(c.small);
                for (2..n + 1) |p| {
                    const t = xsc * W.at(p, p).*;
                    for (1..p) |q| W.at(p, q).* = -std.math.copysign(t, W.at(q, p).*);
                }
            }
            const r = try c.svj(.upper, .compute, .none, n, n, w, n, n, c.u, c.ldu);
            for (1..n + 1) |p| {
                for (1..n + 1) |i| u.at(i, p).* = W.at(i, p).*;
                try blas.scal(c.io, F, n, c.sva[p - 1], W.col(p).ptr, 1);
            }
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

        /// `JRACC` true: a QR of `Rᵀ`, `gesvj` on its `R` with the rotations
        /// accumulated in `V`, then the `Q`s back.
        fn accumulated(c: Self) Error!Svj(F) {
            const al = c.allocator;
            const a = mat(c.a, c.lda);
            const u = mat(c.u, c.ldu);
            const v = mat(c.v, c.ldv);
            const n = c.n;
            const nr = c.nr;
            const xsc = @sqrt(c.small / c.epsln);
            for (1..nr + 1) |p| rowToCol(a, v, p, p, n - p + 1);
            if (c.l2pert) perturbCols(v, n, nr, xsc, true) else zeroTri(v, true, nr - 1, 1, 2);
            const buf = try al.alloc(F, n * nr + 2 * n);
            defer al.free(buf);
            const w2 = buf[0 .. n * nr];
            const tau2 = buf[n * nr ..][0..n];
            const tmp = buf[n * nr + n ..][0..n];
            qr.geqrf(al, c.io, F, n, nr, c.v, c.ldv, tau2) catch |e| return ops.narrow(Error, e);
            const W2 = mat(w2, n);
            for (1..nr + 1) |q| for (q..n + 1) |p| {
                W2.at(p, q).* = v.at(p, q).*;
            };
            for (1..nr + 1) |p| for (p..nr + 1) |q| {
                u.at(q, p).* = v.at(p, q).*;
            };
            if (c.l2pert) {
                for (2..nr + 1) |q| for (1..q) |p| {
                    const t = xsc * @min(@abs(u.at(p, p).*), @abs(u.at(q, q).*));
                    u.at(p, q).* = -std.math.copysign(t, u.at(q, p).*);
                };
            } else zeroTri(u, true, nr - 1, 1, 2);
            const r = try c.svj(.general, .compute, .compute, nr, nr, c.u, c.ldu, n, c.v, c.ldv);
            c.padV();
            try c.ormqrLeft(.n, n, n, nr, w2, n, tau2, c.v, c.ldv);
            permuteRows(v, n, n, c.jpvt, tmp);
            try c.renormalize(v, n, n);
            c.padU(nr);
            try c.finishU();
            c.unpivotU();
            return r;
        }

        /// `X(q, p) := sign(xsc min(|X(p, p)|, |X(q, q)|), X(q, p))` above the
        /// diagonal where it is that small.
        fn perturbUpper(x: View, nr: usize, xsc: F) void {
            for (2..nr + 1) |p| for (1..p) |q| {
                const t = xsc * @min(@abs(x.at(p, p).*), @abs(x.at(q, q).*));
                if (@abs(x.at(q, p).*) <= t) x.at(q, p).* = std.math.copysign(t, x.at(q, p).*);
            };
        }

        /// `DLACPY('A', rows, cols, X, Y)`.
        fn copyAll(x: View, y: View, rows: usize, cols: usize) void {
            for (1..cols + 1) |j| for (1..rows + 1) |i| {
                y.at(i, j).* = x.at(i, j).*;
            };
        }

        /// `DTRSM('L', 'U', op, 'N', k, k, 1, T, B)`: `B := op(T)⁻¹ B`.
        fn solveUpper(c: Self, t: View, op: blas.Op, k: usize, b: []F, ldb: usize) Error!void {
            const tm: ops.Mat(F) = .{ .ptr = t.a.ptr, .rows = k, .cols = k, .ld = t.ld };
            const bm: ops.Mat(F) = .{ .ptr = b.ptr, .rows = k, .cols = k, .ld = ldb };
            try blas.tri(c.allocator, c.io, F, true, true, op, false, 1, tm, bm);
        }
    };
}
