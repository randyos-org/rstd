//! Reference-LAPACK's small auxiliaries the routines share: `xLASCL`,
//! `xLANGE('M')` and the drivers' scaling prologue, `xLARTG`, `xLARFG`,
//! `xLAPY2`, `xLAPY3`, `xLAMRG` and `xLASET`.

const std = @import("std");
const rstd = @import("rstd");
const types = rstd.math.kernels.blas.types;
const util = @import("../blas/util.zig");
const strided = rstd.math.kernels.blas.strided;
const interface = @import("interface.zig");
const ops = @import("ops.zig");
const blas_calls = @import("blas_calls.zig");

const Io = std.Io;
const Float = types.Float;
const isComplex = types.isComplex;
const Uplo = types.Uplo;
const Mat = ops.Mat;
const Error = ops.Error;
const Strided = strided.Strided;
const scalar = ops.scalar;
const zero = ops.zero;
const one = ops.one;
const re = ops.re;
const mulReal = ops.mulReal;
const div = ops.div;
const abs = ops.abs;
const requireFloat = ops.requireFloat;
const nrm2 = blas_calls.nrm2;
const scal = blas_calls.scal;
const scalComplex = blas_calls.scalComplex;

/// `xLASCL` type `G` (with `upper`, type `U`: the upper triangle): `A := A *
/// (to / from)`, in steps that neither overflow nor underflow
/// (`lapack-netlib/SRC/dlascl.f`). `from` is finite and nonzero.
pub fn lascl(comptime T: type, upper: bool, from: Float(T), to: Float(T), a: Mat(T)) void {
    const F = Float(T);
    const smlnum = std.math.floatMin(F);
    const bignum = 1 / smlnum;
    var cfromc = from;
    var ctoc = to;
    while (true) {
        const cfrom1 = cfromc * smlnum;
        var f: F = undefined;
        var done = true;
        if (cfrom1 == cfromc) {
            f = ctoc / cfromc;
        } else {
            const cto1 = ctoc / bignum;
            if (cto1 == ctoc) {
                f = ctoc;
                cfromc = 1;
            } else if (@abs(cfrom1) > @abs(ctoc) and ctoc != 0) {
                f = smlnum;
                done = false;
                cfromc = cfrom1;
            } else if (@abs(cto1) > @abs(cfromc)) {
                f = bignum;
                done = false;
                ctoc = cto1;
            } else {
                f = ctoc / cfromc;
                if (f == 1) return;
            }
        }
        for (0..a.cols) |j| for (a.col(j)[0..if (upper) @min(j + 1, a.rows) else a.rows]) |*x| {
            x.* = mulReal(T, x.*, f);
        };
        if (done) return;
    }
}

/// `xLANGE('M')`: the largest `|a(i, j)|`, NaN if any is NaN.
pub fn normMax(comptime T: type, a: Mat(T)) Float(T) {
    var x: Float(T) = 0;
    for (0..a.cols) |j| for (0..a.rows) |i| {
        const v = abs(T, a.get(i, j));
        if (std.math.isNan(v)) return v;
        x = @max(x, v);
    };
    return x;
}

/// The scale `dgesvd.f`, `dgeev.f` and `dgels.f` bring a matrix of
/// max-norm `anrm` to: `SMLNUM` below it, `BIGNUM` above, else none.
pub fn scaleTo(comptime F: type, anrm: F, smlnum: F) ?F {
    const bignum = 1 / smlnum;
    return if (anrm > 0 and anrm < smlnum) smlnum else if (anrm > bignum) bignum else null;
}

/// The drivers' prologue (`dgeev.f:341-359`, `dgees.f`, `dgesvd.f`): `A`'s
/// max-norm, `NanInA` or `InfInA` for a NaN or an infinity in it, then `A`
/// brought by `scaleTo` into `[SMLNUM, BIGNUM]`, `SMLNUM = sqrt(safmin) /
/// eps`. Undo it with `lascl(T, false, to, anrm, ...)`.
pub fn scaleIn(comptime T: type, a: Mat(T)) error{ NanInA, InfInA }!struct { anrm: Float(T), to: ?Float(T) } {
    const F = Float(T);
    const anrm = normMax(T, a);
    if (std.math.isNan(anrm)) return error.NanInA;
    if (std.math.isInf(anrm)) return error.InfInA;
    const smlnum = @sqrt(std.math.floatMin(F)) / std.math.floatEps(F);
    const to = scaleTo(F, anrm, smlnum);
    if (to) |t| lascl(T, false, anrm, t, a);
    return .{ .anrm = anrm, .to = to };
}

/// `DLARTG` (`dlartg.f90`): `[c s; -s c] [f; g] = [r; 0]`, `r` with `f`'s
/// sign.
pub fn lartg(comptime F: type, f: F, g: F) struct { c: F, s: F, r: F } {
    const safmin = std.math.floatMin(F);
    const safmax = 1 / safmin;
    const rtmin = @sqrt(safmin);
    const rtmax = @sqrt(safmax / 2);
    const f1 = @abs(f);
    const g1 = @abs(g);
    if (g == 0) return .{ .c = 1, .s = 0, .r = f };
    if (f == 0) return .{ .c = 0, .s = std.math.copysign(@as(F, 1), g), .r = g1 };
    if (f1 > rtmin and f1 < rtmax and g1 > rtmin and g1 < rtmax) {
        const d = @sqrt(f * f + g * g);
        const r = std.math.copysign(d, f);
        return .{ .c = f1 / d, .s = g / r, .r = r };
    }
    const u = @min(safmax, @max(safmin, f1, g1));
    const fs = f / u;
    const gs = g / u;
    const d = @sqrt(fs * fs + gs * gs);
    const r = std.math.copysign(d, f);
    return .{ .c = @abs(fs) / d, .s = gs / r, .r = r * u };
}

/// `?LARFG` (`dlarfg.f`, `zlarfg.f`): the reflector `H = I - tau v vᴴ`,
/// `v(0) = 1`, with `Hᴴ [alpha; x] = [beta; 0]`, `beta` real; `beta`
/// replaces `alpha`, `v`'s tail `x` (the reference's `n - 1` elements);
/// returns `tau`. Complex division is Smith's (`div`) where `zlarfg.f`
/// takes `ZLADIV`. `x`'s norm sums in memory order, as `asum`'s.
pub fn larfg(io: Io, comptime T: type, alpha: *T, x_view: Strided(T)) Error!T {
    const F = Float(T);
    const cx = comptime isComplex(T);
    const n = x_view.n + 1;
    const x = x_view.data.ptr;
    const inc: usize = @abs(x_view.stride);
    if (!cx and n == 1) return zero(T);
    var xnorm = nrm2(io, T, n - 1, x, inc);
    var alphr = re(T, alpha.*);
    var alphi: F = if (cx) alpha.*.im else 0;
    if (xnorm == 0 and alphi == 0) return zero(T);
    var beta = -std.math.copysign(if (cx) lapy3(F, alphr, alphi, xnorm) else lapy2(F, alphr, xnorm), alphr);
    // `DLAMCH('S') / DLAMCH('E')`, `E` being half of `eps`
    const safmin = std.math.floatMin(F) / (std.math.floatEps(F) / 2);
    var knt: usize = 0;
    if (@abs(beta) < safmin) {
        const rsafmn = 1 / safmin;
        while (true) {
            knt += 1;
            try scal(io, T, n - 1, rsafmn, x, inc);
            beta *= rsafmn;
            alphi *= rsafmn;
            alphr *= rsafmn;
            if (!(@abs(beta) < safmin and knt < 20)) break;
        }
        xnorm = nrm2(io, T, n - 1, x, inc);
        beta = -std.math.copysign(if (cx) lapy3(F, alphr, alphi, xnorm) else lapy2(F, alphr, xnorm), alphr);
    }
    var tau: T = undefined;
    if (cx) {
        tau = .init((beta - alphr) / beta, -alphi / beta);
        const s = div(T, one(T), .init(alphr - beta, alphi));
        try scalComplex(io, T, n - 1, s, x, inc);
    } else {
        tau = (beta - alphr) / beta;
        try scal(io, T, n - 1, 1 / (alphr - beta), x, inc);
    }
    for (0..knt) |_| beta *= safmin;
    alpha.* = scalar(T, beta);
    return tau;
}

/// `DLAPY2` (`dlapy2.f`): `sqrt(x² + y²)` without overflow, NaN kept.
pub fn lapy2(comptime F: type, x: F, y: F) F {
    if (std.math.isNan(x)) return x;
    if (std.math.isNan(y)) return y;
    const w = @max(@abs(x), @abs(y));
    const z = @min(@abs(x), @abs(y));
    if (z == 0 or w > std.math.floatMax(F)) return w;
    return w * @sqrt(1 + (z / w) * (z / w));
}

/// `DLAPY3` (`dlapy3.f`): `sqrt(x² + y² + z²)` without overflow.
pub fn lapy3(comptime F: type, x: F, y: F, z: F) F {
    const xa = @abs(x);
    const ya = @abs(y);
    const za = @abs(z);
    const w = @max(xa, ya, za);
    if (w == 0 or w > std.math.floatMax(F)) return xa + ya + za;
    return w * @sqrt((xa / w) * (xa / w) + (ya / w) * (ya / w) + (za / w) * (za / w));
}

/// `xLASRT`'s `ID`: `'I'` or `'D'`.
pub const SortOrder = enum { increasing, decreasing };

/// `xLASRT` (`dlasrt.f`): `d` sorted in `order`, by its quicksort (median of
/// three, an explicit stack) with insertion sort below `SELECT` = 20. Values
/// move by assignment, never as bytes: `std.sort`'s swaps of an `f128` do not
/// compile on POWER (issue #185, #562, #1290).
pub fn lasrt(comptime F: type, comptime order: SortOrder, d: []F) void {
    const before = struct {
        fn f(a: F, b: F) bool {
            return if (order == .increasing) a < b else a > b;
        }
    }.f;
    const select = 20;
    if (d.len < 2) return;
    // `STACK(2, 32)`: ranges, inclusive
    var stack: [32][2]usize = undefined;
    var top: usize = 1;
    stack[0] = .{ 0, d.len - 1 };
    while (top > 0) {
        top -= 1;
        const start = stack[top][0];
        const endd = stack[top][1];
        if (endd - start <= select and endd > start) {
            for (start + 1..endd + 1) |i| {
                var j = i;
                while (j > start and before(d[j], d[j - 1])) : (j -= 1) {
                    const t = d[j];
                    d[j] = d[j - 1];
                    d[j - 1] = t;
                }
            }
        } else if (endd - start > select) {
            const d1 = d[start];
            const d2 = d[endd];
            const d3 = d[(start + endd) / 2];
            const pivot = if (d1 < d2)
                (if (d3 < d1) d1 else if (d3 < d2) d3 else d2)
            else
                (if (d3 < d2) d2 else if (d3 < d1) d3 else d1);
            // Hoare's partition, as the reference's labels 60 to 80 (`'D'`)
            // and 90 to 110 (`'I'`)
            var i = start;
            var j = endd;
            var first = true;
            while (true) {
                if (!first) j -= 1;
                while (before(pivot, d[j])) j -= 1;
                if (!first) i += 1;
                while (before(d[i], pivot)) i += 1;
                first = false;
                if (i < j) {
                    const t = d[i];
                    d[i] = d[j];
                    d[j] = t;
                } else break;
            }
            if (j - start > endd - j - 1) {
                stack[top] = .{ start, j };
                stack[top + 1] = .{ j + 1, endd };
            } else {
                stack[top] = .{ j + 1, endd };
                stack[top + 1] = .{ start, j };
            }
            top += 2;
        }
    }
}

/// `xLAMRG` (`dlamrg.f`): `index` (`n1 + n2`) the ascending merge of
/// `a[0..n1]` and `a[n1..][0..n2]`, each sorted ascending (`up`) or
/// descending; ties take the first list's entry first.
pub fn lamrg(comptime F: type, n1: usize, n2: usize, a: []const F, up1: bool, up2: bool, index: []usize) void {
    var left1 = n1;
    var left2 = n2;
    var ind1: usize = if (up1) 0 else n1 -% 1;
    var ind2: usize = if (up2) n1 else n1 + n2 -% 1;
    for (index[0 .. n1 + n2]) |*x| {
        const first = left2 == 0 or (left1 > 0 and a[ind1] <= a[ind2]);
        if (first) {
            x.* = ind1;
            ind1 = if (up1) ind1 +% 1 else ind1 -% 1;
            left1 -= 1;
        } else {
            x.* = ind2;
            ind2 = if (up2) ind2 +% 1 else ind2 -% 1;
            left2 -= 1;
        }
    }
}

/// What `laset` returns: a reversed `uplo`, a slice too short or a leading
/// dimension too small.
pub const LasetError = interface.UploError || interface.ShapeError;

/// `?LASET` (`dlaset.f`, `zlaset.f`): the `m x n` `A`'s off-diagonal
/// entries set to `alpha` and its diagonal to `beta`; with `uplo`, only that
/// strict triangle and the diagonal, the rest untouched (null: all of it).
pub fn laset(comptime T: type, uplo: ?Uplo, m: usize, n: usize, alpha: T, beta: T, a: []T, lda: usize) LasetError!void {
    comptime requireFloat(T, "laset");
    if (uplo) |u| if (u.isRev()) return error.UnsupportedUplo;
    try util.holds(a.len, m, n, lda);
    if (m == 0 or n == 0) return;
    const rows = m;
    const la = lda;
    for (0..n) |j| {
        const from = if (uplo == .l) @min(j, rows) else 0;
        const to = if (uplo == .u) @min(j + 1, rows) else rows;
        for (from..to) |i| a[i + j * la] = if (i == j) beta else alpha;
    }
}
