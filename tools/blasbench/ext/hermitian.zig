//! The Hermitian LAPACK entries beside `lapack.zig`'s `sytrf` and `syevd`:
//! `sygst` (`hegst` complex) and `hetrf` (issue #120).

const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const libs = @import("../libs/__root__.zig");
const xr = @import("__root__.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");
const rc = @import("race.zig");
const el = @import("lapack.zig");

const lapack = rstd.math.kernels.lapack;
const Prec = bb.Prec;
const cast = libs.cast;
const Num = libs.Num;
const rstd_alloc = libs.rstd_alloc;
const Buf = xr.Buf;
const Fill = xr.Fill;
const Prep = xr.Prep;
const Restore = xr.Restore;
const Shape = xr.Shape;
const Ch = pr.Ch;
const In = pr.In;
const Pair = pr.Pair;
const cadd = pr.cadd;
const cconj = pr.cconj;
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const fc = pr.fc;
const one_c = pr.one_c;
const Work = wk.Work;
const symAt = rc.symAt;

/// `sygst` (`hegst` complex), `itype` 1, upper: `A := inv(Uᴴ) A inv(U)` on
/// `potrf`'s `U` of a positive definite `B` (`Prep.sygst`); ReLAPACK's in rstd.
pub const Sygst = struct {
    pub const name = "sygst";
    pub const shape: Shape = .mm;
    pub const fill: Fill = .spd;
    pub const prep: Prep = .sygst;
    pub const restore: Restore = .{ .a = true };
    pub const out: Buf = .a;
    pub fn flops(n: f64) f64 {
        return n * n * n;
    }
    pub fn sym(comptime p: Prec) []const u8 {
        return p.name ++ (if (p.complex) "hegst" else "sygst");
    }
    pub fn Sig(comptime p: Prec) type {
        return fn (In, Ch, In, [*]p.F, In, [*]p.F, In, *c_int, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        f(&one_c, &fc.U, &n, w.a.ptr, &n, w.b.ptr, &n, &w.info, 1);
    }
    pub const has_rstd = @hasDecl(lapack, "sygst");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        const T = Num(p);
        const a = libs.matrix(T, cast(p, w.a.ptr), n, n, n);
        const b = libs.matrix(T, cast(p, w.b.ptr), n, n, n);
        if (comptime p.complex)
            try lapack.hegst(rstd_alloc, libs.rstd_io, T, .ax_equals_lambda_bx, .u, w.n, a, w.n, b, w.n)
        else
            try lapack.sygst(rstd_alloc, libs.rstd_io, T, .ax_equals_lambda_bx, .u, w.n, a, w.n, b, w.n);
    }
    /// `Uᴴ C U` against `A`, upper triangle; `C` Hermitian from its upper one.
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
        if (i > j) return null;
        const n = w.n;
        var s: Pair = .{ 0, 0 };
        var mag: f64 = 0;
        for (0..i + 1) |k| {
            const u = cconj(w.at(.b, k + i * n));
            var t: Pair = .{ 0, 0 };
            var tm: f64 = 0;
            for (0..j + 1) |l| {
                const c = symAt(p, w, .a, true, k, l);
                const v = w.at(.b, l + j * n);
                t = cadd(t, cmul(c, v));
                tm += cmag(c) * cmag(v);
            }
            s = cadd(s, cmul(u, t));
            mag += cmag(u) * tm;
        }
        return .{ cdist(s, w.at(.orig, i + j * n)), mag };
    }
};

/// `hetrf`, complex only: `sytrf`'s Hermitian form on the same `A`; no residual.
pub const Hetrf = struct {
    pub const name = "hetrf";
    pub const complex_only = true;
    pub const shape: Shape = .mm;
    pub const fill: Fill = .spd;
    pub const restore: Restore = .{ .a = true };
    pub const out: Buf = .a;
    pub const flops = el.Sytrf.flops;
    pub const Sig = el.Sytrf.Sig;
    pub const lib = el.Sytrf.lib;
    pub const has_rstd = @hasDecl(lapack, "hetrf");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        _ = try lapack.hetrf(rstd_alloc, libs.rstd_io, Num(p), .u, w.n, libs.matrix(Num(p), cast(p, w.a.ptr), n, n, n), w.n, w.spiv);
    }
};
