//! The small `gemm` entries of `lib3`, named only: square `C += op(A) op(B)`
//! at the orders OpenBLAS's small-matrix path takes (`M N K <= 64³`,
//! `kernel/arm64/gemm_small_kernel_permit_sve.c`), real only as its SVE
//! kernels are (issue #1315).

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
const cadd = pr.cadd;
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const num = pr.num;
const sc = pr.sc;
const Work = wk.Work;

/// `op(A)` and `op(B)`: each untransposed (`n`) or transposed (`t`).
pub const Form = enum { nn, nt, tn, tt };

/// `alpha` and `beta` 1.
pub fn SmallGemm(comptime form: Form) type {
    const ta = form == .tn or form == .tt;
    const tb = form == .nt or form == .tt;
    return struct {
        pub const name = std.fmt.comptimePrint("gemm-small-{t}", .{form});
        pub const shape: Shape = .mm;
        pub const out: Buf = .c;
        pub const named_only = true;
        pub const real_only = true;
        pub const sizes = [_]usize{ 4, 8, 12, 16, 24, 32, 48, 64 };
        pub fn flops(n: f64) f64 {
            return 2 * n * n * n;
        }
        pub fn sym(comptime p: Prec) []const u8 {
            return p.name ++ "gemm";
        }
        pub const Sig = e3.Gemm3.Sig;
        pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
            const n = w.ni();
            const one = sc(p, 1);
            const ca: u8 = if (ta) 'T' else 'N';
            const cb: u8 = if (tb) 'T' else 'N';
            f(&ca, &cb, &n, &n, &n, &one, w.a.ptr, &n, w.b.ptr, &n, &one, w.c.ptr, &n, 1, 1);
        }
        pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
            const n = w.in();
            const u: usize = @intCast(n);
            const T = Num(p);
            const a = libs.matrix(T, cast(p, w.a.ptr), n, n, n);
            const b = libs.matrix(T, cast(p, w.b.ptr), n, n, n);
            const c = libs.matrix(T, cast(p, w.c.ptr), n, n, n);
            try blas.gemm(rstd_alloc, libs.rstd_io, T, if (ta) .t else .n, if (tb) .t else .n, u, u, u, num(p, 1), a, u, b, u, num(p, 1), c, u);
        }
        pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
            const at = i + j * w.n;
            var s = w.at(.c0, at);
            var mag = cmag(s);
            for (0..w.n) |l| {
                const x = w.at(.a0, if (ta) l + i * w.n else i + l * w.n);
                const y = w.at(.b0, if (tb) j + l * w.n else l + j * w.n);
                s = cadd(s, cmul(x, y));
                mag += cmag(x) * cmag(y);
            }
            return .{ cdist(s, w.at(.c, at)), mag };
        }
    };
}
