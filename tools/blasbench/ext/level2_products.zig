//! The level-2 entries that fold per-chunk partials (issue #1551): `sbmv`,
//! `spmv`, `tbmv`, `trmv`; upper, no transpose, non-unit. Complex types race
//! the Hermitian `hbmv` and `hpmv`.

const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const kernels = @import("../kernels/__root__.zig");
const libs = @import("../libs/__root__.zig");
const xr = @import("__root__.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");

const blas = rstd.math.kernels.blas;
const Prec = bb.Prec;
const gemv_alpha = kernels.gemv_alpha;
const cast = libs.cast;
const Num = libs.Num;
const rstd_alloc = libs.rstd_alloc;
const Buf = xr.Buf;
const Restore = xr.Restore;
const Shape = xr.Shape;
const band_k = xr.band_k;
const Ch = pr.Ch;
const In = pr.In;
const Pair = pr.Pair;
const Sc = pr.Sc;
const band_kc = pr.band_kc;
const cadd = pr.cadd;
const cconj = pr.cconj;
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const cnum = pr.cnum;
const fc = pr.fc;
const num = pr.num;
const one_c = pr.one_c;
const sc = pr.sc;
const Work = wk.Work;

/// The upper band's rows, `lda`.
const band_lda = band_k + 1;

/// `A[i, k]` of the symmetric or Hermitian matrix whose upper triangle sits
/// in `a0` at `at(n, i, k)` for `i <= k`; a Hermitian diagonal is read real.
fn hermAt(comptime p: Prec, w: *const Work(p), comptime at: fn (usize, usize, usize) usize, i: usize, k: usize) Pair {
    if (i < k) return w.at(.a0, at(w.n, i, k));
    const v = w.at(.a0, at(w.n, k, i));
    if (!p.complex) return v;
    return if (i == k) .{ v[0], 0 } else cconj(v);
}

/// `|y0 + alpha s - y|` and the size of its terms, `s` row `i` of `A x` over
/// columns `lo..hi`.
fn mvResidual(comptime p: Prec, w: *const Work(p), comptime at: fn (usize, usize, usize) usize, i: usize, lo: usize, hi: usize) [2]f64 {
    var s: Pair = .{ 0, 0 };
    var mag: f64 = 0;
    for (lo..hi) |k| {
        const a = hermAt(p, w, at, i, k);
        const x = w.at(.b0, k);
        s = cadd(s, cmul(a, x));
        mag += cmag(a) * cmag(x);
    }
    const al = cnum(p, gemv_alpha);
    const y0 = w.at(.c0, i);
    return .{ cdist(cadd(y0, cmul(al, s)), w.at(.c, i)), cmag(y0) + cmag(al) * mag };
}

fn bandAt(_: usize, i: usize, k: usize) usize {
    return band_k + i - k + k * band_lda;
}

pub const Sbmv = struct {
    pub const name = "sbmv";
    pub const shape: Shape = .band;
    pub const band_rows = band_lda;
    pub const band_terms = 2 * band_k + 1;
    pub const out: Buf = .c;
    pub fn flops(n: f64) f64 {
        return 2 * n * (2 * band_k + 1);
    }
    pub fn sym(comptime p: Prec) []const u8 {
        return p.name ++ (if (p.complex) "hbmv" else "sbmv");
    }
    pub fn Sig(comptime p: Prec) type {
        return fn (Ch, In, In, *const Sc(p), [*]p.F, In, [*]p.F, In, *const Sc(p), [*]p.F, In, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        const lda: c_int = band_lda;
        const al = sc(p, gemv_alpha);
        const one = sc(p, 1);
        f(&fc.U, &n, &band_kc, &al, w.a.ptr, &lda, w.b.ptr, &one_c, &one, w.c.ptr, &one_c, 1);
    }
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        const a = libs.matrix(Num(p), cast(p, w.a.ptr), band_lda, n, band_lda);
        const x = libs.view(Num(p), cast(p, w.b.ptr), n, 1).toConst();
        const y = libs.view(Num(p), cast(p, w.c.ptr), n, 1);
        const f = if (p.complex) blas.hbmv else blas.sbmv;
        try f(rstd_alloc, libs.rstd_io, Num(p), .u, band_k, num(p, gemv_alpha), a, band_lda, x, num(p, 1), y);
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, _: usize) ?[2]f64 {
        return mvResidual(p, w, bandAt, i, i -| band_k, @min(w.n, i + band_k + 1));
    }
};

fn packedAt(_: usize, i: usize, k: usize) usize {
    return i + k * (k + 1) / 2;
}

/// `A` packed in the first `n (n + 1) / 2` entries of the `mv` shape's square.
pub const Spmv = struct {
    pub const name = "spmv";
    pub const shape: Shape = .mv;
    pub const out: Buf = .c;
    pub fn flops(n: f64) f64 {
        return 2 * n * n;
    }
    pub fn sym(comptime p: Prec) []const u8 {
        return p.name ++ (if (p.complex) "hpmv" else "spmv");
    }
    pub fn Sig(comptime p: Prec) type {
        return fn (Ch, In, *const Sc(p), [*]p.F, [*]p.F, In, *const Sc(p), [*]p.F, In, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        const al = sc(p, gemv_alpha);
        const one = sc(p, 1);
        f(&fc.U, &n, &al, w.a.ptr, w.b.ptr, &one_c, &one, w.c.ptr, &one_c, 1);
    }
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        const ap = cast(p, w.a.ptr)[0..packedAt(0, 0, w.n)];
        const x = libs.view(Num(p), cast(p, w.b.ptr), n, 1).toConst();
        const y = libs.view(Num(p), cast(p, w.c.ptr), n, 1);
        const f = if (p.complex) blas.hpmv else blas.spmv;
        try f(rstd_alloc, libs.rstd_io, Num(p), .u, num(p, gemv_alpha), ap, x, num(p, 1), y);
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, _: usize) ?[2]f64 {
        return mvResidual(p, w, packedAt, i, 0, w.n);
    }
};

/// `|(U x0)_i - x_i|` and the size of its terms, `U` upper at `at`, columns
/// `i..hi`.
fn triResidual(comptime p: Prec, w: *const Work(p), comptime at: fn (usize, usize, usize) usize, i: usize, hi: usize) [2]f64 {
    var s: Pair = .{ 0, 0 };
    var mag: f64 = 0;
    for (i..hi) |k| {
        const a = w.at(.a0, at(w.n, i, k));
        const x = w.at(.b0, k);
        s = cadd(s, cmul(a, x));
        mag += cmag(a) * cmag(x);
    }
    return .{ cdist(s, w.at(.b, i)), mag };
}

pub const Tbmv = struct {
    pub const name = "tbmv";
    pub const shape: Shape = .band;
    pub const band_rows = band_lda;
    pub const restore: Restore = .{ .b = true };
    pub const out: Buf = .b;
    pub fn flops(n: f64) f64 {
        return 2 * n * band_lda;
    }
    pub fn Sig(comptime p: Prec) type {
        return fn (Ch, Ch, Ch, In, In, [*]p.F, In, [*]p.F, In, usize, usize, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        const lda: c_int = band_lda;
        f(&fc.U, &fc.N, &fc.N, &n, &band_kc, w.a.ptr, &lda, w.b.ptr, &one_c, 1, 1, 1);
    }
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        try blas.tbmv(rstd_alloc, libs.rstd_io, Num(p), .u, .n, .n, band_k, libs.matrix(Num(p), cast(p, w.a.ptr), band_lda, n, band_lda), band_lda, libs.view(Num(p), cast(p, w.b.ptr), n, 1));
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, _: usize) ?[2]f64 {
        return triResidual(p, w, bandAt, i, @min(w.n, i + band_k + 1));
    }
};

fn fullAt(n: usize, i: usize, k: usize) usize {
    return i + k * n;
}

pub const Trmv = struct {
    pub const name = "trmv";
    pub const shape: Shape = .mv;
    pub const restore: Restore = .{ .b = true };
    pub const out: Buf = .b;
    pub fn flops(n: f64) f64 {
        return n * n;
    }
    pub fn Sig(comptime p: Prec) type {
        return fn (Ch, Ch, Ch, In, [*]p.F, In, [*]p.F, In, usize, usize, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        f(&fc.U, &fc.N, &fc.N, &n, w.a.ptr, &n, w.b.ptr, &one_c, 1, 1, 1);
    }
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        try blas.trmv(rstd_alloc, libs.rstd_io, Num(p), .u, .n, .n, libs.matrix(Num(p), cast(p, w.a.ptr), n, n, n), @intCast(n), libs.view(Num(p), cast(p, w.b.ptr), n, 1));
    }
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, _: usize) ?[2]f64 {
        return triResidual(p, w, fullAt, i, w.n);
    }
};
