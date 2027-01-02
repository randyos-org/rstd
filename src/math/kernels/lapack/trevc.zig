//! Eigenvectors of a Schur form, `trevc3`, from Reference-LAPACK (BSD-3, as
//! OpenBLAS v0.3.34-317 ships it in `lapack-netlib/SRC/`): `dtrevc3.f` and
//! `ztrevc3.f`, the real 1 x 1 and 2 x 2 solves by `sylvester.laln2`. Faer's
//! back substitution (`evd/mod.rs`) has no guard against overflow; these
//! scale each vector as it grows (`SCALE`, `BIGNUM`), so a vector that would
//! overflow comes out scaled down instead.

const std = @import("std");
const rstd = @import("rstd");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");
const norm = @import("norm.zig");
const sylvester = @import("sylvester.zig");
const util = @import("../blas/util.zig");
const interface = @import("interface.zig");
const ScratchCache = rstd.math.kernels.blas.ScratchCache;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Mat = ops.Mat;
const Float = ops.Float;

/// `dtrevc3.f`'s and `ztrevc3.f`'s constants: `SMLNUM = UNFL (N / ULP)`,
/// `BIGNUM = (1 - ULP) / SMLNUM`.
fn Limits(comptime F: type) type {
    return struct {
        ulp: F,
        smlnum: F,
        bignum: F,

        fn of(n: usize) @This() {
            const ulp = std.math.floatEps(F);
            const smlnum = std.math.floatMin(F) * (@as(F, @floatFromInt(n)) / ulp);
            return .{ .ulp = ulp, .smlnum = smlnum, .bignum = (1 - ulp) / smlnum };
        }
    };
}

fn scal(comptime F: type, x: []F, s: F) void {
    for (x) |*v| v.* *= s;
}

/// `x[0..j] -= alpha t(0..j, c)`, `DAXPY`.
fn axpyCol(comptime F: type, t: Mat(F), c: usize, j: usize, alpha: F, x: [*]F) void {
    for (0..j) |k| x[k] -= alpha * t.get(k, c);
}

/// `DDOT(t(from..to, c), x[from..to])`.
fn dotCol(comptime F: type, t: Mat(F), c: usize, from: usize, to: usize, x: [*]const F) F {
    var s: F = 0;
    for (from..to) |k| s += t.get(k, c) * x[k];
    return s;
}

/// `x`'s rows `from..to` (and `y`'s, a real pair's imaginary part) scaled so
/// the largest `|x(k)| + |y(k)|` (`|re| + |im|` for complex) is 1, as
/// `HOWMNY = 'A'` and `'B'` leave them. A zero vector stays zero, where
/// `dtrevc3.f` and `ztrevc3.f` scale by `1 / 0` unguarded and leave NaN: a
/// deliberate deviation (issue #90); valid input never gives one.
fn normalize(comptime T: type, x: [*]T, y: ?[*]T, from: usize, to: usize) void {
    var emax: Float(T) = 0;
    for (from..to) |k| emax = @max(emax, ops.abs1(T, x[k]) + (if (y) |v| ops.abs1(T, v[k]) else 0));
    if (emax == 0) return;
    const remax = 1 / emax;
    for (x[from..to]) |*e| e.* = ops.mulReal(T, e.*, remax);
    if (y) |v| {
        for (v[from..to]) |*e| e.* = ops.mulReal(T, e.*, remax);
    }
}

/// `dtrevc3.f` with `SIDE = 'R'` or `'L'`, `HOWMNY = 'A'`: the right
/// (`T x = λ x`, upper triangular) or left (`uᴴ T = λ uᴴ`, lower
/// triangular) eigenvectors of the upper quasi-triangular `t` (Schur form,
/// standardized 2 x 2 blocks) into `x`, `n x n`. A complex pair takes two
/// columns, the real and imaginary parts, the one of positive imaginary part
/// `λ` first. `cn` (`n`) is scratch.
pub fn real(comptime F: type, right: bool, t: Mat(F), x: Mat(F), cn: []F) void {
    const n = t.rows;
    const lim = Limits(F).of(n);
    x.fill(0);
    // the strictly upper part's column 1-norms, against overflow
    for (0..n) |j| cn[j] = colNorm(F, t, j);
    if (right) realRight(F, t, x, cn, lim) else realLeft(F, t, x, cn, lim);
}

fn colNorm(comptime F: type, t: Mat(F), j: usize) F {
    var s: F = 0;
    for (0..j) |i| s += @abs(t.get(i, j));
    return s;
}

fn realRight(comptime F: type, t: Mat(F), x: Mat(F), cn: []const F, lim: Limits(F)) void {
    const n = t.rows;
    var ki = n;
    while (ki > 0) {
        ki -= 1;
        const wr = t.get(ki, ki);
        if (ki == 0 or t.get(ki, ki - 1) == 0) {
            const smin = @max(lim.ulp * @abs(wr), lim.smlnum);
            const v = x.col(ki);
            v[ki] = 1;
            for (0..ki) |k| v[k] = -t.get(k, ki);
            // [ T(0:ki, 0:ki) - wr ] x = scale v, bottom up
            var j = ki;
            while (j > 0) {
                j -= 1;
                if (j == 0 or t.get(j, j - 1) == 0) {
                    var r = sylvester.laln2(F, false, 1, 1, smin, t.col(j) + j, t.ld, .{ .{ v[j], 0 }, .{ 0, 0 } }, wr, 0);
                    // keep the update of the rest from overflowing
                    if (r.xnorm > 1 and cn[j] > lim.bignum / r.xnorm) {
                        r.x[0][0] /= r.xnorm;
                        r.scale /= r.xnorm;
                    }
                    if (r.scale != 1) scal(F, v[0 .. ki + 1], r.scale);
                    v[j] = r.x[0][0];
                    axpyCol(F, t, j, j, r.x[0][0], v);
                } else {
                    var r = sylvester.laln2(F, false, 2, 1, smin, t.col(j - 1) + j - 1, t.ld, .{ .{ v[j - 1], 0 }, .{ v[j], 0 } }, wr, 0);
                    if (r.xnorm > 1) {
                        const beta = @max(cn[j - 1], cn[j]);
                        if (beta > lim.bignum / r.xnorm) {
                            r.x[0][0] /= r.xnorm;
                            r.x[1][0] /= r.xnorm;
                            r.scale /= r.xnorm;
                        }
                    }
                    if (r.scale != 1) scal(F, v[0 .. ki + 1], r.scale);
                    v[j - 1] = r.x[0][0];
                    v[j] = r.x[1][0];
                    axpyCol(F, t, j - 1, j - 1, r.x[0][0], v);
                    axpyCol(F, t, j, j - 1, r.x[1][0], v);
                    j -= 1;
                }
            }
            normalize(F, v, null, 0, ki + 1);
            continue;
        }
        // the pair (ki - 1, ki): λ = wr + i wi
        const wi = @sqrt(@abs(t.get(ki, ki - 1))) * @sqrt(@abs(t.get(ki - 1, ki)));
        const smin = @max(lim.ulp * (@abs(wr) + @abs(wi)), lim.smlnum);
        const xr = x.col(ki - 1);
        const xi = x.col(ki);
        if (@abs(t.get(ki - 1, ki)) >= @abs(t.get(ki, ki - 1))) {
            xr[ki - 1] = 1;
            xi[ki] = wi / t.get(ki - 1, ki);
        } else {
            xr[ki - 1] = -wi / t.get(ki, ki - 1);
            xi[ki] = 1;
        }
        xr[ki] = 0;
        xi[ki - 1] = 0;
        for (0..ki - 1) |k| {
            xr[k] = -xr[ki - 1] * t.get(k, ki - 1);
            xi[k] = -xi[ki] * t.get(k, ki);
        }
        var j = ki - 1;
        while (j > 0) {
            j -= 1;
            if (j == 0 or t.get(j, j - 1) == 0) {
                var r = sylvester.laln2(F, false, 1, 2, smin, t.col(j) + j, t.ld, .{ .{ xr[j], xi[j] }, .{ 0, 0 } }, wr, wi);
                if (r.xnorm > 1 and cn[j] > lim.bignum / r.xnorm) {
                    r.x[0][0] /= r.xnorm;
                    r.x[0][1] /= r.xnorm;
                    r.scale /= r.xnorm;
                }
                if (r.scale != 1) {
                    scal(F, xr[0 .. ki + 1], r.scale);
                    scal(F, xi[0 .. ki + 1], r.scale);
                }
                xr[j] = r.x[0][0];
                xi[j] = r.x[0][1];
                axpyCol(F, t, j, j, r.x[0][0], xr);
                axpyCol(F, t, j, j, r.x[0][1], xi);
            } else {
                var r = sylvester.laln2(F, false, 2, 2, smin, t.col(j - 1) + j - 1, t.ld, .{ .{ xr[j - 1], xi[j - 1] }, .{ xr[j], xi[j] } }, wr, wi);
                if (r.xnorm > 1) {
                    const beta = @max(cn[j - 1], cn[j]);
                    if (beta > lim.bignum / r.xnorm) {
                        const rec = 1 / r.xnorm;
                        for (&r.x) |*row| for (row) |*e| {
                            e.* *= rec;
                        };
                        r.scale *= rec;
                    }
                }
                if (r.scale != 1) {
                    scal(F, xr[0 .. ki + 1], r.scale);
                    scal(F, xi[0 .. ki + 1], r.scale);
                }
                xr[j - 1] = r.x[0][0];
                xr[j] = r.x[1][0];
                xi[j - 1] = r.x[0][1];
                xi[j] = r.x[1][1];
                axpyCol(F, t, j - 1, j - 1, r.x[0][0], xr);
                axpyCol(F, t, j, j - 1, r.x[1][0], xr);
                axpyCol(F, t, j - 1, j - 1, r.x[0][1], xi);
                axpyCol(F, t, j, j - 1, r.x[1][1], xi);
                j -= 1;
            }
        }
        normalize(F, xr, xi, 0, ki + 1);
        ki -= 1;
    }
}

/// The left solves' guard (`VMAX`, `VCRIT`): before a right-hand side whose
/// column norm `beta` could overflow it, the vector is scaled by
/// `1 / VMAX`.
fn Growth(comptime F: type) type {
    return struct {
        vmax: F = 1,
        vcrit: F,

        fn guard(g: *@This(), beta: F, bignum: F, vs: []const []F) void {
            if (beta <= g.vcrit) return;
            const rec = 1 / g.vmax;
            for (vs) |v| scal(F, v, rec);
            g.vmax = 1;
            g.vcrit = bignum;
        }

        fn grew(g: *@This(), m: F, bignum: F) void {
            g.vmax = @max(m, g.vmax);
            g.vcrit = bignum / g.vmax;
        }
    };
}

fn realLeft(comptime F: type, t: Mat(F), x: Mat(F), cn: []const F, lim: Limits(F)) void {
    const n = t.rows;
    var ki: usize = 0;
    while (ki < n) {
        const wr = t.get(ki, ki);
        if (ki + 1 == n or t.get(ki + 1, ki) == 0) {
            const smin = @max(lim.ulp * @abs(wr), lim.smlnum);
            const v = x.col(ki);
            v[ki] = 1;
            for (ki + 1..n) |k| v[k] = -t.get(ki, k);
            // [ T(ki+1:n, ki+1:n) - wr ]ᵀ x = scale v, top down
            var g: Growth(F) = .{ .vcrit = lim.bignum };
            var j = ki + 1;
            while (j < n) {
                if (j + 1 == n or t.get(j + 1, j) == 0) {
                    g.guard(cn[j], lim.bignum, &.{v[ki..n]});
                    v[j] -= dotCol(F, t, j, ki + 1, j, v);
                    const r = sylvester.laln2(F, false, 1, 1, smin, t.col(j) + j, t.ld, .{ .{ v[j], 0 }, .{ 0, 0 } }, wr, 0);
                    if (r.scale != 1) scal(F, v[ki..n], r.scale);
                    v[j] = r.x[0][0];
                    g.grew(@abs(v[j]), lim.bignum);
                    j += 1;
                } else {
                    g.guard(@max(cn[j], cn[j + 1]), lim.bignum, &.{v[ki..n]});
                    v[j] -= dotCol(F, t, j, ki + 1, j, v);
                    v[j + 1] -= dotCol(F, t, j + 1, ki + 1, j, v);
                    const r = sylvester.laln2(F, true, 2, 1, smin, t.col(j) + j, t.ld, .{ .{ v[j], 0 }, .{ v[j + 1], 0 } }, wr, 0);
                    if (r.scale != 1) scal(F, v[ki..n], r.scale);
                    v[j] = r.x[0][0];
                    v[j + 1] = r.x[1][0];
                    g.grew(@max(@abs(v[j]), @abs(v[j + 1])), lim.bignum);
                    j += 2;
                }
            }
            normalize(F, v, null, ki, n);
            ki += 1;
            continue;
        }
        // the pair (ki, ki + 1): uᴴ T = (wr + i wi) uᴴ
        const wi = @sqrt(@abs(t.get(ki, ki + 1))) * @sqrt(@abs(t.get(ki + 1, ki)));
        const smin = @max(lim.ulp * (@abs(wr) + @abs(wi)), lim.smlnum);
        const xr = x.col(ki);
        const xi = x.col(ki + 1);
        if (@abs(t.get(ki, ki + 1)) >= @abs(t.get(ki + 1, ki))) {
            xr[ki] = wi / t.get(ki, ki + 1);
            xi[ki + 1] = 1;
        } else {
            xr[ki] = 1;
            xi[ki + 1] = -wi / t.get(ki + 1, ki);
        }
        xr[ki + 1] = 0;
        xi[ki] = 0;
        for (ki + 2..n) |k| {
            xr[k] = -xr[ki] * t.get(ki, k);
            xi[k] = -xi[ki + 1] * t.get(ki + 1, k);
        }
        var g: Growth(F) = .{ .vcrit = lim.bignum };
        var j = ki + 2;
        while (j < n) {
            if (j + 1 == n or t.get(j + 1, j) == 0) {
                g.guard(cn[j], lim.bignum, &.{ xr[ki..n], xi[ki..n] });
                xr[j] -= dotCol(F, t, j, ki + 2, j, xr);
                xi[j] -= dotCol(F, t, j, ki + 2, j, xi);
                const r = sylvester.laln2(F, false, 1, 2, smin, t.col(j) + j, t.ld, .{ .{ xr[j], xi[j] }, .{ 0, 0 } }, wr, -wi);
                if (r.scale != 1) {
                    scal(F, xr[ki..n], r.scale);
                    scal(F, xi[ki..n], r.scale);
                }
                xr[j] = r.x[0][0];
                xi[j] = r.x[0][1];
                g.grew(@max(@abs(xr[j]), @abs(xi[j])), lim.bignum);
                j += 1;
            } else {
                g.guard(@max(cn[j], cn[j + 1]), lim.bignum, &.{ xr[ki..n], xi[ki..n] });
                xr[j] -= dotCol(F, t, j, ki + 2, j, xr);
                xi[j] -= dotCol(F, t, j, ki + 2, j, xi);
                xr[j + 1] -= dotCol(F, t, j + 1, ki + 2, j, xr);
                xi[j + 1] -= dotCol(F, t, j + 1, ki + 2, j, xi);
                const r = sylvester.laln2(F, true, 2, 2, smin, t.col(j) + j, t.ld, .{ .{ xr[j], xi[j] }, .{ xr[j + 1], xi[j + 1] } }, wr, -wi);
                if (r.scale != 1) {
                    scal(F, xr[ki..n], r.scale);
                    scal(F, xi[ki..n], r.scale);
                }
                xr[j] = r.x[0][0];
                xi[j] = r.x[0][1];
                xr[j + 1] = r.x[1][0];
                xi[j + 1] = r.x[1][1];
                g.grew(@max(@max(@abs(r.x[0][0]), @abs(r.x[0][1])), @max(@abs(r.x[1][0]), @abs(r.x[1][1]))), lim.bignum);
                j += 2;
            }
        }
        normalize(F, xr, xi, ki, n);
        ki += 2;
    }
}

/// `ztrevc3.f` with `SIDE = 'R'` or `'L'`, `HOWMNY = 'A'`: the right or left
/// eigenvectors of the upper triangular `t` into `x` (`n x n`), each a
/// shifted triangular solve by `latrs` (`ZLATRS`) with its diagonal raised
/// to `SMIN` where smaller. `t`'s diagonal is shifted in place and
/// restored. `rwork` (`n`) and `diag` (`n`) are scratch.
///
/// The left solve passes `ZLATRS` the norms of `T`'s columns `ki+1..n`,
/// bounds on its submatrix's; `ztrevc3.f` passes columns `1..n-ki`, which
/// belong to other columns (issue #261).
pub fn complex(al: Allocator, io: Io, comptime T: type, right: bool, t: Mat(T), x: Mat(T), rwork: []Float(T), diag: []T) ops.Error!void {
    const F = Float(T);
    const n = t.rows;
    const lim = Limits(F).of(n);
    x.fill(ops.zero(T));
    for (0..n) |i| diag[i] = t.get(i, i);
    for (0..n) |j| {
        rwork[j] = 0;
        for (0..j) |i| rwork[j] += ops.abs1(T, t.get(i, j));
    }
    for (0..n) |step| {
        const ki = if (right) n - 1 - step else step;
        const lam = diag[ki];
        const smin = @max(lim.ulp * ops.abs1(T, lam), lim.smlnum);
        const v = x.col(ki);
        v[ki] = ops.one(T);
        // the rows solved: above `ki` (right) or below (left)
        const lo = if (right) 0 else ki + 1;
        const hi = if (right) ki else n;
        for (lo..hi) |k| {
            v[k] = if (right) ops.neg(T, t.get(k, ki)) else ops.neg(T, ops.conj(T, t.get(ki, k)));
            const d = ops.sub(T, diag[k], lam);
            t.at(k, k).* = if (ops.abs1(T, d) < smin) ops.scalar(T, smin) else d;
        }
        if (hi > lo) {
            const scale = try norm.scaledSolve(al, io, T, true, if (right) .n else .c, false, true, hi - lo, t.col(lo) + lo, t.ld, v + lo, rwork.ptr + lo);
            v[ki] = ops.scalar(T, scale);
        }
        for (lo..hi) |k| t.at(k, k).* = diag[k];
        // largest `|re| + |im|` to 1 (`IZAMAX`, `ZDSCAL`)
        normalize(T, v, null, if (right) 0 else ki, if (right) ki + 1 else n);
    }
}

// ---- trevc3, every SIDE and HOWMNY ---------------------------------------------------

/// `trevc3`'s vectors (`SIDE`): right (`R`), left (`L`) or both (`B`).
pub const EigenvectorSide = enum { right, left, both };
/// `trevc3`'s `HOWMNY`: every vector of `T` (`A`), every one times the
/// `Q` given in `vl`/`vr` (`B`), or those `select` picks (`S`).
pub const EigenvectorSelection = enum { all, back_transformed, selected };

/// What `trevc3` returns: a slice too short (`t`, `select` under `n`, `vl`
/// or `vr` when computed) or a leading dimension too small,
/// `MissingSelect` for `.selected` without `select`, `TooFewColumns` when `mm` is
/// short of the columns the vectors need.
pub const Trevc3Error = interface.ShapeError || error{ MissingSelect, TooFewColumns } || Allocator.Error || Io.Cancelable;

/// `?TREVC3` (`dtrevc3.f`, `ztrevc3.f`): eigenvectors of the `n x n` Schur
/// form `T` (real: upper quasi-triangular with standardized 2 x 2 blocks, as
/// `hseqr` leaves it), right (`T x = λ x`) into `vr`, left (`uᴴ T = λ uᴴ`)
/// into `vl`, each `n x mm`. A real complex pair takes two columns, its
/// real and imaginary parts, the positive-imaginary `λ` first. Each vector
/// is scaled so its largest entry (`|re| + |im|`) is 1, and with `.back_transformed` after
/// the multiplication by the `Q` given in `vl`/`vr` (from `orghr` and
/// `hseqr`, so the vectors are `A`'s). With `.selected`, only the vectors `select`
/// picks, in order; a real pair picked by either entry takes both columns,
/// `select` then marking its first only, as the reference does. Returns
/// the columns used (the reference's `m`). `T` is restored on return (the
/// complex solves scale its diagonal in place).
pub fn trevc3(allocator: Allocator, io: Io, comptime T: type, side: EigenvectorSide, howmny: EigenvectorSelection, select: ?[]bool, n: usize, t: []T, ldt: usize, vl: []T, ldvl: usize, vr: []T, ldvr: usize, mm: usize) Trevc3Error!usize {
    comptime ops.requireFloat(T, "trevc3");
    const left = side != .right;
    const right = side != .left;
    if (howmny == .selected and select == null) return error.MissingSelect;
    if (select) |sel| if (howmny == .selected and sel.len < n) return error.SliceTooShort;
    try util.holds(t.len, n, n, ldt);
    if (left) try util.holds(vl.len, n, mm, ldvl);
    if (right) try util.holds(vr.len, n, mm, ldvr);
    const un = n;
    const tm: Mat(T) = .{ .ptr = t.ptr, .rows = un, .cols = un, .ld = ldt };
    var count = un;
    if (howmny == .selected) {
        const sel = select.?;
        count = 0;
        var j: usize = 0;
        while (j < un) : (j += 1) {
            if (pairAt(T, tm, j)) {
                if (sel[j] or sel[j + 1]) {
                    sel[j] = true;
                    sel[j + 1] = false;
                    count += 2;
                }
                j += 1;
            } else if (sel[j]) count += 1;
        }
    }
    if (mm < count) return error.TooFewColumns;
    if (un == 0 or count == 0) return count;
    const x = try ops.alloc(T, allocator, un, un);
    defer ops.free(T, allocator, x);
    const cn = try allocator.alloc(Float(T), un);
    defer allocator.free(cn);
    const diag = try allocator.alloc(T, if (comptime ops.isComplex(T)) un else 0);
    defer allocator.free(diag);
    for ([_]bool{ true, false }) |r| {
        if ((r and !right) or (!r and !left)) continue;
        const dst: Mat(T) = if (r)
            .{ .ptr = vr.ptr, .rows = un, .cols = mm, .ld = ldvr }
        else
            .{ .ptr = vl.ptr, .rows = un, .cols = mm, .ld = ldvl };
        if (comptime ops.isComplex(T)) try complex(allocator, io, T, r, tm, x, cn, diag) else real(T, r, tm, x, cn);
        switch (howmny) {
            .all => dst.sub(0, 0, un, un).copyFrom(x),
            .back_transformed => {
                const q = try ops.alloc(T, allocator, un, un);
                defer ops.free(T, allocator, q);
                q.copyFrom(dst.sub(0, 0, un, un));
                try blas_calls.gemm(allocator, io, T, .n, .n, ops.one(T), q, x, ops.zero(T), dst.sub(0, 0, un, un));
                var j: usize = 0;
                while (j < un) : (j += 1) {
                    if (comptime ops.isComplex(T)) {
                        normalize(T, dst.col(j), null, 0, un);
                    } else if (pairAt(T, tm, j)) {
                        normalize(T, dst.col(j), dst.col(j + 1), 0, un);
                        j += 1;
                    } else normalize(T, dst.col(j), null, 0, un);
                }
            },
            .selected => {
                const sel = select.?;
                var c: usize = 0;
                var j: usize = 0;
                while (j < un) : (j += 1) {
                    const two = pairAt(T, tm, j);
                    if (sel[j]) {
                        @memcpy(dst.col(c)[0..un], x.col(j)[0..un]);
                        c += 1;
                        if (two) {
                            @memcpy(dst.col(c)[0..un], x.col(j + 1)[0..un]);
                            c += 1;
                        }
                    }
                    if (two) j += 1;
                }
            },
        }
    }
    return count;
}

/// `trevc3`, its scratch from `cache` (`ScratchCache`, issue #1482).
pub fn trevc3With(cache: *ScratchCache, io: Io, comptime T: type, side: EigenvectorSide, howmny: EigenvectorSelection, select: ?[]bool, n: usize, t: []T, ldt: usize, vl: []T, ldvl: usize, vr: []T, ldvr: usize, mm: usize) Trevc3Error!usize {
    return trevc3(cache.allocator(), io, T, side, howmny, select, n, t, ldt, vl, ldvl, vr, ldvr, mm);
}

/// A real 2 x 2 block (a complex pair) starts at `j`.
fn pairAt(comptime T: type, t: Mat(T), j: usize) bool {
    if (comptime ops.isComplex(T)) return false;
    return j + 1 < t.rows and t.get(j + 1, j) != 0;
}
