//! One-sided Jacobi's work on a column pair, shared by `gsvj0`, `gsvj1`
//! and `gesvj` (#1024, #1027): Reference-LAPACK 3.12.0's `dgsvj0.f`,
//! `dgsvj1.f`, `dgesvj.f` and their complex forms `zgsvj0.f`, `zgsvj1.f`
//! (`lapack-netlib/SRC/`, OpenBLAS v0.3.34-794-gdbf2c24c9; modified BSD)
//! repeat it inline. Real: `A`'s columns are scaled by `d` (the matrix is
//! `A diag(d)`), the rotations fast and scaled. Complex: plain rotations
//! with a complex sine, `d` the phases the reference carries. `sva` holds
//! the columns' norms. Indices are 0-based.

const std = @import("std");
const rstd = @import("rstd");
const mem = rstd.mem;
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const blas = @import("blas_calls.zig");
const norm = @import("norm.zig");
const auxiliary = @import("auxiliary.zig");
const strided = rstd.math.kernels.blas.strided;

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;

/// One sweep's counters, `dgsvj0.f`'s `MXAAPQ`, `MXSINJ`, `ISWROT`,
/// `NOTROT` and `PSKIPPED`.
pub fn Counters(comptime F: type) type {
    return struct { mxaapq: F = 0, mxsinj: F = 0, iswrot: usize = 0, notrot: usize = 0, pskipped: usize = 0 };
}

/// The sweep's matrices and constants (`dgsvj0.f`'s locals), `T` real or
/// complex.
pub fn Pair(comptime T: type) type {
    const F = Float(T);
    const complex = isComplex(T);
    return struct {
        io: Io,
        m: usize,
        a: []T,
        lda: usize,
        d: []T,
        sva: []F,
        /// `V`'s `mvl` rows (`n` for `JOBV = 'V'`, `mv` for `'A'`), or none.
        v: ?[]T,
        ldv: usize,
        mvl: usize,
        /// `m` values.
        work: []T,
        sfmin: F,
        small: F,
        big: F,
        rootbig: F,
        rootsfmin: F,
        rooteps: F,
        bigtheta: F,
        tol: F,
        /// Complex only: whether a rotation updates `d` (`zgsvj0.f`'s and
        /// `zgsvj1.f`'s `D(p) = -D(q) OMPQ`; `zgesvj.f` leaves it).
        phases: bool = true,

        const Self = @This();

        pub fn init(io: Io, m: usize, a: []T, lda: usize, d: []T, sva: []F, v: ?[]T, ldv: usize, mvl: usize, work: []T, eps: F, sfmin: F, tol: F) Self {
            const rootsfmin = @sqrt(sfmin);
            return .{
                .io = io,
                .m = m,
                .a = a,
                .lda = lda,
                .d = d,
                .sva = sva,
                .v = v,
                .ldv = ldv,
                .mvl = mvl,
                .work = work,
                .sfmin = sfmin,
                .small = sfmin / eps,
                .big = 1 / sfmin,
                .rootbig = 1 / rootsfmin,
                .rootsfmin = rootsfmin,
                .rooteps = @sqrt(eps),
                .bigtheta = 1 / @sqrt(eps),
                .tol = tol,
            };
        }

        pub fn col(s: Self, j: usize) [*]T {
            return s.a[j * s.lda ..].ptr;
        }

        fn vcol(s: Self, j: usize) [*]T {
            return s.v.?[j * s.ldv ..].ptr;
        }

        /// `|x|`, the reference's `ABS` of `AAPQ`.
        pub fn mag(x: T) F {
            return if (complex) ops.abs(T, x) else @abs(x);
        }

        /// Column `p`'s norm, times `d(p)` for a real `T`: `?NRM2` where
        /// `guess` is in `(rootsfmin, rootbig)`, else `?LASSQ`.
        pub fn colNorm(s: Self, p: usize, guess: F) F {
            const scaled: F = if (complex) 1 else s.d[p];
            if (guess < s.rootbig and guess > s.rootsfmin) return blas.nrm2(s.io, T, s.m, s.col(p), 1) * scaled;
            var scale: F = 0;
            var sumsq: F = 1;
            norm.lassq(T, strided.ConstStrided(T).of(s.col(p)[0..s.m]), &scale, &sumsq);
            return scale * @sqrt(sumsq) * scaled;
        }

        /// Columns `p` and `q` swapped with their `sva`, `d` and `V` columns.
        pub fn swapCols(s: Self, p: usize, q: usize) ops.Error!void {
            try blas.swap(s.io, T, s.m, s.col(p), 1, s.col(q), 1);
            if (s.v != null) try blas.swap(s.io, T, s.mvl, s.vcol(p), 1, s.vcol(q), 1);
            mem.swap(F, &s.sva[p], &s.sva[q]);
            mem.swap(T, &s.d[p], &s.d[q]);
        }

        /// The cosine of the angle between columns `p` and `q` (`AAPQ`),
        /// norms `aapp` and `aaqq`, and whether a rotation is safe
        /// (`ROTOK`); `both` takes the off-diagonal blocks' symmetric test.
        pub fn cosine(s: Self, p: usize, q: usize, aapp: F, aaqq: F, both: bool) ops.Error!Cosine {
            return if (complex) s.cosineComplex(p, q, aapp, aaqq, both) else s.cosineReal(p, q, aapp, aaqq, both);
        }

        pub const Cosine = struct { aapq: T, rotok: bool };

        /// `dgsvj0.f`'s cosine of the scaled columns.
        fn cosineReal(s: Self, p: usize, q: usize, aapp: F, aaqq: F, both: bool) ops.Error!Cosine {
            const m = s.m;
            if (aaqq >= 1) {
                const rotok = if (both and aapp < aaqq) s.small * aaqq <= aapp else s.small * aapp <= aaqq;
                if (aapp < s.big / aaqq) {
                    const dt = try blas.dot(s.io, T, false, m, s.col(p), 1, s.col(q), 1);
                    return .{ .aapq = (dt * s.d[p] * s.d[q] / aaqq) / aapp, .rotok = rotok };
                }
                @memcpy(s.work[0..m], s.col(p)[0..m]);
                auxiliary.lascl(T, false, aapp, s.d[p], column(T, s.work[0..m]));
                const dt = try blas.dot(s.io, T, false, m, s.work.ptr, 1, s.col(q), 1);
                return .{ .aapq = dt * s.d[q] / aaqq, .rotok = rotok };
            }
            const rotok = if (both and aapp < aaqq) aaqq <= aapp / s.small else aapp <= aaqq / s.small;
            if (aapp > s.small / aaqq) {
                const dt = try blas.dot(s.io, T, false, m, s.col(p), 1, s.col(q), 1);
                return .{ .aapq = (dt * s.d[p] * s.d[q] / aaqq) / aapp, .rotok = rotok };
            }
            @memcpy(s.work[0..m], s.col(q)[0..m]);
            auxiliary.lascl(T, false, aaqq, s.d[q], column(T, s.work[0..m]));
            const dt = try blas.dot(s.io, T, false, m, s.work.ptr, 1, s.col(p), 1);
            return .{ .aapq = dt * s.d[p] / aapp, .rotok = rotok };
        }

        /// `zgsvj0.f`'s cosine: `ZDOTC` of the unscaled columns; below 1
        /// the diagonal blocks divide by `aapp` first, the off-diagonal ones
        /// by the larger norm.
        fn cosineComplex(s: Self, p: usize, q: usize, aapp: F, aaqq: F, both: bool) ops.Error!Cosine {
            const m = s.m;
            if (aaqq >= 1) {
                const rotok = if (both and aapp < aaqq) s.small * aaqq <= aapp else s.small * aapp <= aaqq;
                if (aapp < s.big / aaqq) {
                    const dt = try blas.dot(s.io, T, true, m, s.col(p), 1, s.col(q), 1);
                    return .{ .aapq = ops.divReal(T, ops.divReal(T, dt, aaqq), aapp), .rotok = rotok };
                }
                @memcpy(s.work[0..m], s.col(p)[0..m]);
                auxiliary.lascl(T, false, aapp, 1, column(T, s.work[0..m]));
                const dt = try blas.dot(s.io, T, true, m, s.work.ptr, 1, s.col(q), 1);
                return .{ .aapq = ops.divReal(T, dt, aaqq), .rotok = rotok };
            }
            const rotok = if (both and aapp < aaqq) aaqq <= aapp / s.small else aapp <= aaqq / s.small;
            if (aapp > s.small / aaqq) {
                const dt = try blas.dot(s.io, T, true, m, s.col(p), 1, s.col(q), 1);
                const first, const second = if (both) .{ @max(aaqq, aapp), @min(aaqq, aapp) } else .{ aapp, aaqq };
                return .{ .aapq = ops.divReal(T, ops.divReal(T, dt, first), second), .rotok = rotok };
            }
            @memcpy(s.work[0..m], s.col(q)[0..m]);
            auxiliary.lascl(T, false, aaqq, 1, column(T, s.work[0..m]));
            const dt = try blas.dot(s.io, T, true, m, s.col(p), 1, s.work.ptr, 1);
            return .{ .aapq = ops.divReal(T, dt, aapp), .rotok = rotok };
        }

        /// The rotation of columns `p` and `q` that zeroes `aapq`, their
        /// norms updated (`aapp` is `p`'s, `sva[q]` `q`'s) and recomputed
        /// where they fell by `rooteps`; `mxsinj` the largest sine. `both`
        /// is the off-diagonal blocks' form: the angle's sign follows which
        /// column is larger, the norm test squares its ratio.
        pub fn rotate(s: Self, p: usize, q: usize, aapp: *F, aaqq: F, aapq: T, rotok: bool, both: bool, mxsinj: *F) ops.Error!void {
            const aapp0 = aapp.*;
            if (complex) try s.rotateComplex(p, q, aapp, aaqq, aapq, rotok, both, mxsinj) else try s.rotateReal(p, q, aapp, aaqq, aapq, rotok, both, mxsinj);
            // norms recomputed where cancellation took most of them
            const rq = s.sva[q] / aaqq;
            if (rq * rq <= s.rooteps) s.sva[q] = s.colNorm(q, aaqq);
            const rp = aapp.* / aapp0;
            if ((if (both) rp * rp else rp) <= s.rooteps) {
                aapp.* = s.colNorm(p, aapp.*);
                s.sva[p] = aapp.*;
            }
        }

        fn rotateReal(s: Self, p: usize, q: usize, aapp: *F, aaqq: F, aapq: F, rotok: bool, both: bool, mxsinj: *F) ops.Error!void {
            const m = s.m;
            const d = s.d;
            const aapp0 = aapp.*;
            if (rotok) {
                var aqoap = aaqq / aapp.*;
                var apoaq = aapp.* / aaqq;
                var theta = -0.5 * @abs(aqoap - apoaq) / aapq;
                if (both and aaqq > aapp0) theta = -theta;
                if (@abs(theta) > s.bigtheta) {
                    const t = 0.5 / theta;
                    try s.rotm(p, q, t * d[p] / d[q], -t * d[q] / d[p]);
                    s.sva[q] = aaqq * @sqrt(@max(0, 1 + t * apoaq * aapq));
                    aapp.* *= @sqrt(@max(0, 1 - t * aqoap * aapq));
                    mxsinj.* = @max(mxsinj.*, @abs(t));
                } else {
                    var thsign = -std.math.copysign(@as(F, 1), aapq);
                    if (both and aaqq > aapp0) thsign = -thsign;
                    const t = 1 / (theta + thsign * @sqrt(1 + theta * theta));
                    const cs = @sqrt(1 / (1 + t * t));
                    const sn = t * cs;
                    mxsinj.* = @max(mxsinj.*, @abs(sn));
                    s.sva[q] = aaqq * @sqrt(@max(0, 1 + t * apoaq * aapq));
                    aapp.* *= @sqrt(@max(0, 1 - t * aqoap * aapq));
                    apoaq = d[p] / d[q];
                    aqoap = d[q] / d[p];
                    if (d[p] >= 1 and d[q] >= 1) {
                        d[p] *= cs;
                        d[q] *= cs;
                        try s.rotm(p, q, t * apoaq, -t * aqoap);
                    } else if (d[p] >= 1 or (d[q] < 1 and d[p] >= d[q])) {
                        // `q` into `p`, then `p` into `q`
                        try s.axpy2(q, p, -t * aqoap);
                        try s.axpy2(p, q, cs * sn * apoaq);
                        d[p] *= cs;
                        d[q] /= cs;
                    } else {
                        try s.axpy2(p, q, t * apoaq);
                        try s.axpy2(q, p, -cs * sn * aqoap);
                        d[p] /= cs;
                        d[q] *= cs;
                    }
                }
            } else if (!both or aapp.* > aaqq) {
                // too close to rotate: `q` less its projection on `p`
                @memcpy(s.work[0..m], s.col(p)[0..m]);
                auxiliary.lascl(T, false, aapp.*, 1, column(T, s.work[0..m]));
                auxiliary.lascl(T, false, aaqq, 1, column(T, s.col(q)[0..m]));
                try blas.axpy(s.io, T, m, -aapq * d[p] / d[q], s.work.ptr, 1, s.col(q), 1);
                auxiliary.lascl(T, false, 1, aaqq, column(T, s.col(q)[0..m]));
                s.sva[q] = aaqq * @sqrt(@max(0, 1 - aapq * aapq));
                mxsinj.* = @max(mxsinj.*, s.sfmin);
            } else {
                @memcpy(s.work[0..m], s.col(q)[0..m]);
                auxiliary.lascl(T, false, aaqq, 1, column(T, s.work[0..m]));
                auxiliary.lascl(T, false, aapp.*, 1, column(T, s.col(p)[0..m]));
                try blas.axpy(s.io, T, m, -aapq * d[q] / d[p], s.work.ptr, 1, s.col(p), 1);
                auxiliary.lascl(T, false, 1, aapp.*, column(T, s.col(p)[0..m]));
                s.sva[p] = aapp.* * @sqrt(@max(0, 1 - aapq * aapq));
                mxsinj.* = @max(mxsinj.*, s.sfmin);
            }
        }

        /// `zgsvj0.f`'s rotation: `ZROT` with the sine times `conj(ompq)`,
        /// `ompq = aapq / |aapq|`, then `d(p) = -d(q) ompq`.
        fn rotateComplex(s: Self, p: usize, q: usize, aapp: *F, aaqq: F, aapq: T, rotok: bool, both: bool, mxsinj: *F) ops.Error!void {
            const m = s.m;
            const aapp0 = aapp.*;
            const aapq1 = -ops.abs(T, aapq);
            const ompq = ops.divReal(T, aapq, ops.abs(T, aapq));
            if (rotok) {
                const aqoap = aaqq / aapp.*;
                const apoaq = aapp.* / aaqq;
                var theta = -0.5 * @abs(aqoap - apoaq) / aapq1;
                if (both and aaqq > aapp0) theta = -theta;
                var sine: F = undefined;
                var cs: F = 1;
                if (@abs(theta) > s.bigtheta) {
                    const t = 0.5 / theta;
                    sine = t;
                    s.sva[q] = aaqq * @sqrt(@max(0, 1 + t * apoaq * aapq1));
                    aapp.* *= @sqrt(@max(0, 1 - t * aqoap * aapq1));
                    mxsinj.* = @max(mxsinj.*, @abs(t));
                } else {
                    var thsign = -std.math.copysign(@as(F, 1), aapq1);
                    if (both and aaqq > aapp0) thsign = -thsign;
                    const t = 1 / (theta + thsign * @sqrt(1 + theta * theta));
                    cs = @sqrt(1 / (1 + t * t));
                    sine = t * cs;
                    mxsinj.* = @max(mxsinj.*, @abs(sine));
                    s.sva[q] = aaqq * @sqrt(@max(0, 1 + t * apoaq * aapq1));
                    aapp.* *= @sqrt(@max(0, 1 - t * aqoap * aapq1));
                }
                const sn = ops.mulReal(T, ops.conj(T, ompq), sine);
                blas.zrot(T, m, s.col(p), 1, s.col(q), 1, cs, sn);
                if (s.v != null) blas.zrot(T, s.mvl, s.vcol(p), 1, s.vcol(q), 1, cs, sn);
                if (s.phases) s.d[p] = ops.neg(T, ops.mul(T, s.d[q], ompq));
            } else if (!both or aapp.* > aaqq) {
                @memcpy(s.work[0..m], s.col(p)[0..m]);
                auxiliary.lascl(T, false, aapp.*, 1, column(T, s.work[0..m]));
                auxiliary.lascl(T, false, aaqq, 1, column(T, s.col(q)[0..m]));
                try blas.axpy(s.io, T, m, ops.neg(T, aapq), s.work.ptr, 1, s.col(q), 1);
                auxiliary.lascl(T, false, 1, aaqq, column(T, s.col(q)[0..m]));
                s.sva[q] = aaqq * @sqrt(@max(0, 1 - aapq1 * aapq1));
                mxsinj.* = @max(mxsinj.*, s.sfmin);
            } else {
                @memcpy(s.work[0..m], s.col(q)[0..m]);
                auxiliary.lascl(T, false, aaqq, 1, column(T, s.work[0..m]));
                auxiliary.lascl(T, false, aapp.*, 1, column(T, s.col(p)[0..m]));
                try blas.axpy(s.io, T, m, ops.neg(T, ops.conj(T, aapq)), s.work.ptr, 1, s.col(p), 1);
                auxiliary.lascl(T, false, 1, aapp.*, column(T, s.col(p)[0..m]));
                s.sva[p] = aapp.* * @sqrt(@max(0, 1 - aapq1 * aapq1));
                mxsinj.* = @max(mxsinj.*, s.sfmin);
            }
        }

        /// The rotations between columns `pfrom ..= pto` and `qfrom ..=
        /// qto` (1-based), an off-diagonal block (`dgsvj0.f`'s loop 2010's
        /// body, `dgsvj1.f`'s); `skipping` is the reference's `i <= SWBAND`.
        /// Returns whether the reference leaves the block row (`GO TO 2011`).
        pub fn offBlock(s: Self, c: *Counters(F), skipping: bool, rowskip: usize, blskip: usize, pfrom: usize, pto: usize, qfrom: usize, qto: usize) ops.Error!bool {
            var ijblsk: usize = 0;
            for (pfrom..pto + 1) |p| {
                var aapp = s.sva[p - 1];
                if (aapp > 0) {
                    c.pskipped = 0;
                    for (qfrom..qto + 1) |q| {
                        const aaqq = s.sva[q - 1];
                        if (aaqq > 0) {
                            const cos = try s.cosine(p - 1, q - 1, aapp, aaqq, true);
                            c.mxaapq = @max(c.mxaapq, mag(cos.aapq));
                            if (mag(cos.aapq) > s.tol) {
                                c.notrot = 0;
                                c.pskipped = 0;
                                c.iswrot += 1;
                                try s.rotate(p - 1, q - 1, &aapp, aaqq, cos.aapq, cos.rotok, true, &c.mxsinj);
                            } else {
                                c.notrot += 1;
                                c.pskipped += 1;
                                ijblsk += 1;
                            }
                        } else {
                            c.notrot += 1;
                            c.pskipped += 1;
                            ijblsk += 1;
                        }
                        if (skipping and ijblsk >= blskip) {
                            s.sva[p - 1] = aapp;
                            c.notrot = 0;
                            return true;
                        }
                        if (skipping and c.pskipped > rowskip) {
                            aapp = -aapp;
                            c.notrot = 0;
                            break;
                        }
                    }
                    s.sva[p - 1] = aapp;
                } else {
                    if (aapp == 0) c.notrot += qto - qfrom + 1;
                    if (aapp < 0) c.notrot = 0;
                }
            }
            return false;
        }

        /// A sweep's end (`n` columns, sweep `i`): the last norm recomputed,
        /// `swband` moved, and whether the sweeps converged, the largest
        /// cosine under `conv tol` (`n tol` in `dgsvj0.f`, `sqrt(n) tol` in
        /// `dgesvj.f`).
        pub fn sweepDone(s: Self, c: Counters(F), i: usize, n: usize, swband: *usize, emptsw: usize, conv: F) bool {
            s.sva[n - 1] = s.colNorm(n - 1, s.sva[n - 1]);
            const nf: F = @floatFromInt(n);
            if (i < swband.* and (c.mxaapq <= @sqrt(s.tol) or c.iswrot <= n)) swband.* = i;
            if (i > swband.* + 1 and c.mxaapq < conv * s.tol and nf * c.mxaapq * c.mxsinj < s.tol) return true;
            return c.notrot >= emptsw;
        }

        /// The `n` columns sorted by `sva`, descending, as the sweeps end.
        pub fn sortColumns(s: Self, n: usize) ops.Error!void {
            for (1..n) |p| {
                const q = blas.iamax(F, n - p + 1, s.sva[p - 1 ..].ptr, 1) + p;
                if (p != q) try s.swapCols(p - 1, q - 1);
            }
        }

        /// `DROTM` with `DPARAM = (0, h21, h12)` on columns `p`, `q` of `A`
        /// and `V`: `x += h12 y`, `y += h21 x`.
        fn rotm(s: Self, p: usize, q: usize, h21: F, h12: F) ops.Error!void {
            rotmCols(F, s.col(p), s.col(q), s.m, h21, h12);
            if (s.v != null) rotmCols(F, s.vcol(p), s.vcol(q), s.mvl, h21, h12);
        }

        /// `col(to) += alpha col(from)` in `A` and `V`.
        fn axpy2(s: Self, from: usize, to: usize, alpha: F) ops.Error!void {
            try blas.axpy(s.io, T, s.m, alpha, s.col(from), 1, s.col(to), 1);
            if (s.v != null) try blas.axpy(s.io, T, s.mvl, alpha, s.vcol(from), 1, s.vcol(to), 1);
        }
    };
}

/// `DROTM`'s `DFLAG = 0` form on two contiguous columns.
fn rotmCols(comptime F: type, x: [*]F, y: [*]F, n: usize, h21: F, h12: F) void {
    for (0..n) |i| {
        const w = x[i];
        const z = y[i];
        x[i] = w + z * h12;
        y[i] = w * h21 + z;
    }
}

/// A column as an `m x 1` matrix, for `lascl`.
pub fn column(comptime T: type, x: []T) ops.Mat(T) {
    return .{ .ptr = x.ptr, .rows = x.len, .cols = 1, .ld = @max(x.len, 1) };
}
