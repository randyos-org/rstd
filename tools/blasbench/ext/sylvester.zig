//! The Sylvester equation's entry beside `lapack.zig`'s `tgsyl`: `trsyl`
//! (issue #120).

const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const libs = @import("../libs/__root__.zig");
const xr = @import("__root__.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");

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
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const csub = pr.csub;
const fc = pr.fc;
const Work = wk.Work;

/// `trsyl`: `A X - X B = scale C`, no transposes (`isgn` -1), on `tgsyl`'s
/// upper triangular `A` and `B` (`work.pencils`), whose diagonals near 2n
/// and -2n keep the equation well conditioned; ReLAPACK's in rstd.
pub const Trsyl = struct {
    pub const name = "trsyl";
    pub const shape: Shape = .mm;
    pub const fill: Fill = .dominant;
    pub const prep: Prep = .tgsyl;
    pub const restore: Restore = .{ .c = true };
    pub const out: Buf = .c;
    const isgn: c_int = -1;
    pub fn flops(n: f64) f64 {
        return 2 * n * n * n;
    }
    pub fn Sig(comptime p: Prec) type {
        return fn (Ch, Ch, In, In, In, [*]p.F, In, [*]p.F, In, [*]p.F, In, *p.F, *c_int, usize, usize) callconv(.c) void;
    }
    pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
        const n = w.ni();
        var scale: p.F = 0;
        f(&fc.N, &fc.N, &isgn, &n, &n, w.a.ptr, &n, w.b.ptr, &n, w.c.ptr, &n, &scale, &w.info, 1, 1);
    }
    pub const has_rstd = @hasDecl(lapack, "trsyl");
    pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
        const n = w.in();
        const T = Num(p);
        _ = try lapack.trsyl(rstd_alloc, libs.rstd_io, T, .n, .n, isgn, w.n, w.n, libs.matrix(T, cast(p, w.a.ptr), n, n, n), w.n, libs.matrix(T, cast(p, w.b.ptr), n, n, n), w.n, libs.matrix(T, cast(p, w.c.ptr), n, n, n), w.n);
    }
    /// `A X - X B` against `C`, `scale` taken as 1.
    pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
        const n = w.n;
        var s: Pair = .{ 0, 0 };
        var mag: f64 = 0;
        for (i..n) |k| {
            const a = w.at(.a, i + k * n);
            const x = w.at(.c, k + j * n);
            s = cadd(s, cmul(a, x));
            mag += cmag(a) * cmag(x);
        }
        for (0..j + 1) |k| {
            const x = w.at(.c, i + k * n);
            const b = w.at(.b, k + j * n);
            s = csub(s, cmul(x, b));
            mag += cmag(x) * cmag(b);
        }
        const r = w.at(.c0, i + j * n);
        return .{ cdist(s, r), mag + cmag(r) };
    }
};
