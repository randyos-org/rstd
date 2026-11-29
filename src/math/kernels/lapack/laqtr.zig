//! `xLAQTR`: a real quasi-triangular system, or the complex one built on it,
//! solved in real arithmetic and scaled against overflow, Reference-LAPACK
//! 3.12.0 (`lapack-netlib/SRC/dlaqtr.f`, OpenBLAS v0.3.34-317; modified
//! BSD), over `laln2`. The reference's 1-based indices are kept. For
//! `trsna` (#987, #988).

const std = @import("std");
const util = @import("../blas/util.zig");
const lapack_laln2 = @import("laln2.zig");

const laln2 = lapack_laln2.laln2;

/// What `laqtr` found: `scale` (at most 1) and, as the reference's `INFO =
/// 1`, whether a pivot below `smin` was raised to it (the solution then
/// perturbed).
pub fn Solved(comptime F: type) type {
    return struct { scale: F, perturbed: bool };
}

/// `DLAQTR`: with `real`, `op(T) p = scale c`, `p` and `c` in `x` (`n`);
/// else `(T + i B) (p + i q) = scale (c + i d)`, with `trans` `(Tᵀ - i Bᵀ)`,
/// for `B` diagonal `w` but for its first row `b` (`b[0]` at `(1, 1)`, `b[j]`
/// at `(1, j + 1)`), `p` and `c` in `x[0..n]`, `q` and `d` in `x[n..2n]`.
/// `T` (`n x n`, `ldt`) is upper quasi-triangular in Schur canonical form,
/// `op` its transpose with `trans`. `work` holds `n`.
pub fn laqtr(comptime F: type, trans: bool, real: bool, n: usize, t: []const F, ldt: usize, b: []const F, w: F, x: []F, work: []F) Solved(F) {
    var out: Solved(F) = .{ .scale = 1, .perturbed = false };
    if (n == 0) return out;
    const eps = std.math.floatEps(F);
    const smlnum = std.math.floatMin(F) / eps;
    const bignum = 1 / smlnum;
    // `DLANGE('M')` of `T`, with `w` and `b` for the complex system
    var xnorm: F = 0;
    for (0..n) |j| for (t[j * ldt ..][0..n]) |v| {
        xnorm = @max(xnorm, @abs(v));
    };
    if (!real) {
        xnorm = @max(xnorm, @abs(w));
        for (b[0..n]) |v| xnorm = @max(xnorm, @abs(v));
    }
    const smin = @max(smlnum, eps * xnorm);
    // the columns' 1-norms above the diagonal
    work[0] = 0;
    for (2..n + 1) |j| {
        var sum: F = 0;
        for (t[(j - 1) * ldt ..][0 .. j - 1]) |v| sum += @abs(v);
        work[j - 1] = sum;
    }
    if (!real) for (2..n + 1) |i| {
        work[i - 1] += @abs(b[i - 1]);
    };
    const n2 = 2 * n;
    const n1 = if (real) n else n2;
    var xmax = absMax(F, x[0..n1]);
    if (xmax > bignum) {
        out.scale = bignum / xmax;
        scal(F, x[0..n1], out.scale);
        xmax = bignum;
    }
    const s: Solver(F) = .{ .t = t, .ldt = ldt, .b = b, .w = w, .x = x, .work = work, .n = n, .smin = smin, .bignum = bignum, .out = &out, .xmax = &xmax };
    if (real) {
        if (!trans) s.realNoTrans() else s.realTrans();
    } else {
        const sminw = @max(eps * @abs(w), smin);
        if (!trans) s.complexNoTrans(sminw) else s.complexTrans(sminw);
    }
    return out;
}

fn absMax(comptime F: type, x: []const F) F {
    var m: F = 0;
    for (x) |v| m = @max(m, @abs(v));
    return m;
}

fn scal(comptime F: type, x: []F, a: F) void {
    for (x) |*v| v.* *= a;
}

/// `x[0..len] += a y[0..len]`.
fn axpy(comptime F: type, len: usize, a: F, y: []const F, x: []F) void {
    for (x[0..len], y[0..len]) |*u, v| u.* += a * v;
}

fn dot(comptime F: type, len: usize, y: []const F, x: []const F) F {
    var sum: F = 0;
    for (x[0..len], y[0..len]) |u, v| sum += u * v;
    return sum;
}

fn Solver(comptime F: type) type {
    return struct {
        t: []const F,
        ldt: usize,
        b: []const F,
        w: F,
        x: []F,
        work: []F,
        n: usize,
        smin: F,
        bignum: F,
        out: *Solved(F),
        xmax: *F,

        const Self = @This();

        fn at(s: Self, i: usize, j: usize) F {
            return s.t[(i - 1) + (j - 1) * s.ldt];
        }

        fn col(s: Self, j: usize) []const F {
            return s.t[(j - 1) * s.ldt ..];
        }

        /// `x` (its first `len`) and `scale` times `rec`.
        fn rescale(s: Self, len: usize, rec: F) void {
            scal(F, s.x[0..len], rec);
            s.out.scale *= rec;
        }

        /// The block ending (`back`) or starting at `j`: its first and last rows.
        fn block(s: Self, j: usize, back: bool) [2]usize {
            if (back) {
                if (j > 1 and s.at(j, j - 1) != 0) return .{ j - 1, j };
            } else if (j < s.n and s.at(j + 1, j) != 0) return .{ j, j + 1 };
            return .{ j, j };
        }

        /// The 2 x 2 block at `j1` by `laln2`, `INFO = 2` reported as perturbed.
        fn solve2(s: Self, ltrans: bool, nw: usize, smin: F, j1: usize, d: [2][2]F, wi: F) lapack_laln2.Laln2(F) {
            const r = laln2(F, ltrans, 2, nw, smin, s.t[(j1 - 1) + (j1 - 1) * s.ldt ..].ptr, s.ldt, d, 0, wi);
            if (r.perturbed) s.out.perturbed = true;
            return r;
        }

        fn realNoTrans(s: Self) void {
            const n = s.n;
            const x = s.x;
            var j = n;
            var jnext = n;
            while (j >= 1) : (j -= 1) {
                if (j > jnext) continue;
                const jj = s.block(j, true);
                const j1 = jj[0];
                const j2 = jj[1];
                jnext = j1 -| 1;
                if (j1 == j2) {
                    var xj = @abs(x[j1 - 1]);
                    var tjj = @abs(s.at(j1, j1));
                    var tmp = s.at(j1, j1);
                    if (tjj < s.smin) {
                        tmp = s.smin;
                        tjj = s.smin;
                        s.out.perturbed = true;
                    }
                    if (xj == 0) continue;
                    if (tjj < 1 and xj > s.bignum * tjj) {
                        const rec = 1 / xj;
                        s.rescale(n, rec);
                        s.xmax.* *= rec;
                    }
                    x[j1 - 1] /= tmp;
                    xj = @abs(x[j1 - 1]);
                    if (xj > 1) {
                        const rec = 1 / xj;
                        if (s.work[j1 - 1] > (s.bignum - s.xmax.*) * rec) s.rescale(n, rec);
                    }
                    if (j1 > 1) {
                        axpy(F, j1 - 1, -x[j1 - 1], s.col(j1), x);
                        s.xmax.* = absMax(F, x[0 .. j1 - 1]);
                    }
                } else {
                    const r = s.solve2(false, 1, s.smin, j1, .{ .{ x[j1 - 1], 0 }, .{ x[j2 - 1], 0 } }, 0);
                    if (r.scale != 1) s.rescale(n, r.scale);
                    x[j1 - 1] = r.x[0][0];
                    x[j2 - 1] = r.x[1][0];
                    const xj = @max(@abs(r.x[0][0]), @abs(r.x[1][0]));
                    if (xj > 1) {
                        const rec = 1 / xj;
                        if (@max(s.work[j1 - 1], s.work[j2 - 1]) > (s.bignum - s.xmax.*) * rec) s.rescale(n, rec);
                    }
                    if (j1 > 1) {
                        axpy(F, j1 - 1, -x[j1 - 1], s.col(j1), x);
                        axpy(F, j1 - 1, -x[j2 - 1], s.col(j2), x);
                        s.xmax.* = absMax(F, x[0 .. j1 - 1]);
                    }
                }
            }
        }

        fn realTrans(s: Self) void {
            const n = s.n;
            const x = s.x;
            var jnext: usize = 1;
            for (1..n + 1) |j| {
                if (j < jnext) continue;
                const jj = s.block(j, false);
                const j1 = jj[0];
                const j2 = jj[1];
                jnext = j2 + 1;
                if (j1 == j2) {
                    var xj = @abs(x[j1 - 1]);
                    if (s.xmax.* > 1) {
                        const rec = 1 / s.xmax.*;
                        if (s.work[j1 - 1] > (s.bignum - xj) * rec) {
                            s.rescale(n, rec);
                            s.xmax.* *= rec;
                        }
                    }
                    x[j1 - 1] -= dot(F, j1 - 1, s.col(j1), x);
                    xj = @abs(x[j1 - 1]);
                    var tjj = @abs(s.at(j1, j1));
                    var tmp = s.at(j1, j1);
                    if (tjj < s.smin) {
                        tmp = s.smin;
                        tjj = s.smin;
                        s.out.perturbed = true;
                    }
                    if (tjj < 1 and xj > s.bignum * tjj) {
                        const rec = 1 / xj;
                        s.rescale(n, rec);
                        s.xmax.* *= rec;
                    }
                    x[j1 - 1] /= tmp;
                    s.xmax.* = @max(s.xmax.*, @abs(x[j1 - 1]));
                } else {
                    const xj = @max(@abs(x[j1 - 1]), @abs(x[j2 - 1]));
                    if (s.xmax.* > 1) {
                        const rec = 1 / s.xmax.*;
                        if (@max(s.work[j2 - 1], s.work[j1 - 1]) > (s.bignum - xj) * rec) {
                            s.rescale(n, rec);
                            s.xmax.* *= rec;
                        }
                    }
                    const d0 = x[j1 - 1] - dot(F, j1 - 1, s.col(j1), x);
                    const d1 = x[j2 - 1] - dot(F, j1 - 1, s.col(j2), x);
                    const r = s.solve2(true, 1, s.smin, j1, .{ .{ d0, 0 }, .{ d1, 0 } }, 0);
                    if (r.scale != 1) s.rescale(n, r.scale);
                    x[j1 - 1] = r.x[0][0];
                    x[j2 - 1] = r.x[1][0];
                    s.xmax.* = @max(@abs(x[j1 - 1]), @abs(x[j2 - 1]), s.xmax.*);
                }
            }
        }

        /// `max |x_k| + |x_(n+k)|` over `k < len`.
        fn pairMax(s: Self, len: usize) F {
            var m: F = 0;
            for (0..len) |k| m = @max(m, @abs(s.x[k]) + @abs(s.x[k + s.n]));
            return m;
        }

        fn complexNoTrans(s: Self, sminw: F) void {
            const n = s.n;
            const n2 = 2 * n;
            const x = s.x;
            const xi = x[n..];
            var j = n;
            var jnext = n;
            while (j >= 1) : (j -= 1) {
                if (j > jnext) continue;
                const jj = s.block(j, true);
                const j1 = jj[0];
                const j2 = jj[1];
                jnext = j1 -| 1;
                if (j1 == j2) {
                    const z = if (j1 == 1) s.b[0] else s.w;
                    var xj = @abs(x[j1 - 1]) + @abs(xi[j1 - 1]);
                    var tjj = @abs(s.at(j1, j1)) + @abs(z);
                    var tmp = s.at(j1, j1);
                    if (tjj < sminw) {
                        tmp = sminw;
                        tjj = sminw;
                        s.out.perturbed = true;
                    }
                    if (xj == 0) continue;
                    if (tjj < 1 and xj > s.bignum * tjj) {
                        const rec = 1 / xj;
                        s.rescale(n2, rec);
                        s.xmax.* *= rec;
                    }
                    const q = util.cdiv(F, x[j1 - 1], xi[j1 - 1], tmp, z);
                    x[j1 - 1] = q[0];
                    xi[j1 - 1] = q[1];
                    xj = @abs(x[j1 - 1]) + @abs(xi[j1 - 1]);
                    if (xj > 1) {
                        const rec = 1 / xj;
                        if (s.work[j1 - 1] > (s.bignum - s.xmax.*) * rec) s.rescale(n2, rec);
                    }
                    if (j1 > 1) {
                        axpy(F, j1 - 1, -x[j1 - 1], s.col(j1), x);
                        axpy(F, j1 - 1, -xi[j1 - 1], s.col(j1), xi);
                        x[0] += s.b[j1 - 1] * xi[j1 - 1];
                        xi[0] -= s.b[j1 - 1] * x[j1 - 1];
                        s.xmax.* = s.pairMax(j1 - 1);
                    }
                } else {
                    const d: [2][2]F = .{ .{ x[j1 - 1], xi[j1 - 1] }, .{ x[j2 - 1], xi[j2 - 1] } };
                    const r = s.solve2(false, 2, sminw, j1, d, -s.w);
                    if (r.scale != 1) s.rescale(n2, r.scale);
                    x[j1 - 1] = r.x[0][0];
                    x[j2 - 1] = r.x[1][0];
                    xi[j1 - 1] = r.x[0][1];
                    xi[j2 - 1] = r.x[1][1];
                    const xj = @max(@abs(r.x[0][0]) + @abs(r.x[0][1]), @abs(r.x[1][0]) + @abs(r.x[1][1]));
                    if (xj > 1) {
                        const rec = 1 / xj;
                        if (@max(s.work[j1 - 1], s.work[j2 - 1]) > (s.bignum - s.xmax.*) * rec) s.rescale(n2, rec);
                    }
                    if (j1 > 1) {
                        axpy(F, j1 - 1, -x[j1 - 1], s.col(j1), x);
                        axpy(F, j1 - 1, -x[j2 - 1], s.col(j2), x);
                        axpy(F, j1 - 1, -xi[j1 - 1], s.col(j1), xi);
                        axpy(F, j1 - 1, -xi[j2 - 1], s.col(j2), xi);
                        x[0] += s.b[j1 - 1] * xi[j1 - 1] + s.b[j2 - 1] * xi[j2 - 1];
                        xi[0] -= s.b[j1 - 1] * x[j1 - 1] + s.b[j2 - 1] * x[j2 - 1];
                        s.xmax.* = s.pairMax(j1 - 1);
                    }
                }
            }
        }

        fn complexTrans(s: Self, sminw: F) void {
            const n = s.n;
            const n2 = 2 * n;
            const x = s.x;
            const xi = x[n..];
            var jnext: usize = 1;
            for (1..n + 1) |j| {
                if (j < jnext) continue;
                const jj = s.block(j, false);
                const j1 = jj[0];
                const j2 = jj[1];
                jnext = j2 + 1;
                if (j1 == j2) {
                    var xj = @abs(x[j1 - 1]) + @abs(xi[j1 - 1]);
                    if (s.xmax.* > 1) {
                        const rec = 1 / s.xmax.*;
                        if (s.work[j1 - 1] > (s.bignum - xj) * rec) {
                            s.rescale(n2, rec);
                            s.xmax.* *= rec;
                        }
                    }
                    x[j1 - 1] -= dot(F, j1 - 1, s.col(j1), x);
                    xi[j1 - 1] -= dot(F, j1 - 1, s.col(j1), xi);
                    if (j1 > 1) {
                        x[j1 - 1] -= s.b[j1 - 1] * xi[0];
                        xi[j1 - 1] += s.b[j1 - 1] * x[0];
                    }
                    xj = @abs(x[j1 - 1]) + @abs(xi[j1 - 1]);
                    const z = if (j1 == 1) s.b[0] else s.w;
                    var tjj = @abs(s.at(j1, j1)) + @abs(z);
                    var tmp = s.at(j1, j1);
                    if (tjj < sminw) {
                        tmp = sminw;
                        tjj = sminw;
                        s.out.perturbed = true;
                    }
                    if (tjj < 1 and xj > s.bignum * tjj) {
                        const rec = 1 / xj;
                        s.rescale(n2, rec);
                        s.xmax.* *= rec;
                    }
                    const q = util.cdiv(F, x[j1 - 1], xi[j1 - 1], tmp, -z);
                    x[j1 - 1] = q[0];
                    xi[j1 - 1] = q[1];
                    s.xmax.* = @max(@abs(x[j1 - 1]) + @abs(xi[j1 - 1]), s.xmax.*);
                } else {
                    const xj = @max(@abs(x[j1 - 1]) + @abs(xi[j1 - 1]), @abs(x[j2 - 1]) + @abs(xi[j2 - 1]));
                    if (s.xmax.* > 1) {
                        const rec = 1 / s.xmax.*;
                        if (@max(s.work[j1 - 1], s.work[j2 - 1]) > (s.bignum - xj) / s.xmax.*) {
                            s.rescale(n2, rec);
                            s.xmax.* *= rec;
                        }
                    }
                    var d: [2][2]F = .{
                        .{ x[j1 - 1] - dot(F, j1 - 1, s.col(j1), x), xi[j1 - 1] - dot(F, j1 - 1, s.col(j1), xi) },
                        .{ x[j2 - 1] - dot(F, j1 - 1, s.col(j2), x), xi[j2 - 1] - dot(F, j1 - 1, s.col(j2), xi) },
                    };
                    d[0][0] -= s.b[j1 - 1] * xi[0];
                    d[1][0] -= s.b[j2 - 1] * xi[0];
                    d[0][1] += s.b[j1 - 1] * x[0];
                    d[1][1] += s.b[j2 - 1] * x[0];
                    const r = s.solve2(true, 2, sminw, j1, d, s.w);
                    if (r.scale != 1) s.rescale(n2, r.scale);
                    x[j1 - 1] = r.x[0][0];
                    x[j2 - 1] = r.x[1][0];
                    xi[j1 - 1] = r.x[0][1];
                    xi[j2 - 1] = r.x[1][1];
                    s.xmax.* = @max(@abs(x[j1 - 1]) + @abs(xi[j1 - 1]), @abs(x[j2 - 1]) + @abs(xi[j2 - 1]), s.xmax.*);
                }
            }
        }
    };
}
