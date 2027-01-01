//! The skinny `gemm` entries of `lib3`: a blocked Householder back-transform's
//! two products on an `n x n` `C` (`householder.applyBlock`, `zlarfb.f`), with
//! `k` reflectors: `C(0..k, :) += Aᴴ B` (`ct`, `A` the leading `n x k` of `a`)
//! and `C += A B` (`nn`, `B` the leading `k x n` of `b`), issue #900.

const std = @import("std");
const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const libs = @import("../libs/__root__.zig");
const xr = @import("__root__.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");
const e3 = @import("level3.zig");

const blas = rstd.math.kernels.blas;
const Prec = bb.Prec;
const cast = libs.cast;
const Num = libs.Num;
const rstd_alloc = libs.rstd_alloc;
const Buf = xr.Buf;
const Shape = xr.Shape;
const Pair = pr.Pair;
const cadd = pr.cadd;
const cconj = pr.cconj;
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const fc = pr.fc;
const num = pr.num;
const sc = pr.sc;
const Work = wk.Work;

pub const Form = enum { ct, nn };

/// `alpha` and `beta` 1.
pub fn SkinnyGemm(comptime k: usize, comptime form: Form) type {
    return struct {
        pub const name = std.fmt.comptimePrint("gemm{d}{t}", .{ k, form });
        pub const shape: Shape = .mm;
        pub const out: Buf = .c;
        pub const named_only = true;
        pub fn flops(n: f64) f64 {
            return 2 * @as(f64, k) * n * n;
        }
        pub fn sym(comptime p: Prec) []const u8 {
            return p.name ++ "gemm";
        }
        pub const Sig = e3.Gemm3.Sig;
        pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
            const n = w.ni();
            const kc: c_int = k;
            const one = sc(p, 1);
            const ta: u8 = if (form == .nn) 'N' else if (p.complex) 'C' else 'T';
            switch (form) {
                .ct => f(&ta, &fc.N, &kc, &n, &n, &one, w.a.ptr, &n, w.b.ptr, &n, &one, w.c.ptr, &n, 1, 1),
                .nn => f(&ta, &fc.N, &n, &n, &kc, &one, w.a.ptr, &n, w.b.ptr, &n, &one, w.c.ptr, &n, 1, 1),
            }
        }
        pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
            const n = w.in();
            const u: usize = @intCast(n);
            const ta: blas.Trans = if (form == .nn) .n else if (p.complex) .c else .t;
            const a = libs.matrix(Num(p), cast(p, w.a.ptr), n, k, n);
            const c = libs.matrix(Num(p), cast(p, w.c.ptr), n, n, n);
            switch (form) {
                .ct => try blas.gemm(rstd_alloc, libs.rstd_io, Num(p), ta, .n, k, u, u, num(p, 1), a, u, libs.matrix(Num(p), cast(p, w.b.ptr), n, n, n), u, num(p, 1), c, u),
                .nn => try blas.gemm(rstd_alloc, libs.rstd_io, Num(p), ta, .n, u, u, k, num(p, 1), a, u, libs.matrix(Num(p), cast(p, w.b.ptr), k, n, n), u, num(p, 1), c, u),
            }
        }
        /// `C`'s entry (i, j) against the product; `ct` writes rows `0..k` only.
        pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
            if (form == .ct and i >= k) return null;
            const at = i + j * w.n;
            var s = w.at(.c0, at);
            var mag = cmag(s);
            for (0..if (form == .ct) w.n else k) |l| {
                const x = if (form == .ct) cconj(w.at(.a0, l + i * w.n)) else w.at(.a0, i + l * w.n);
                const y = w.at(.b0, l + j * w.n);
                s = cadd(s, cmul(x, y));
                mag += cmag(x) * cmag(y);
            }
            return .{ cdist(s, w.at(.c, at)), mag };
        }
    };
}
