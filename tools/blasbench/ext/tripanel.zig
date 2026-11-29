//! The panel entries of `lib3`: `trmm` and `trsm` from the left by `A`'s
//! leading `m x m` upper triangle on an `m x n` `B` (`rows`), the shapes of
//! a blocked Householder back-transform's `T` products (`householder.zig`'s
//! `applyBlock`, `b` 32 to 48; issue #1067).

const std = @import("std");
const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const libs = @import("../libs.zig");
const xr = @import("../ext.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");
const e3 = @import("level3.zig");

const blas = rstd.math.kernels.blas;
const Prec = bb.Prec;
const cast = libs.cast;
const Num = libs.Num;
const rstd_alloc = libs.rstd_alloc;
const Buf = xr.Buf;
const Fill = xr.Fill;
const Restore = xr.Restore;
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
const SigTri = e3.SigTri;
const Work = wk.Work;

/// `trsm` if `solve`, else `trmm`; `A` transposed (conjugated if complex)
/// if `trans`; non-unit, `alpha` 1.
pub fn TriPanel(comptime solve: bool, comptime m: usize, comptime trans: bool) type {
    return struct {
        const base = if (solve) "trsm" else "trmm";
        pub const name = std.fmt.comptimePrint("{s}{d}{s}", .{ base, m, if (trans) "c" else "n" });
        pub const shape: Shape = .mm;
        pub const fill: Fill = if (solve) .dominant else .general;
        pub const restore: Restore = .{ .b = true };
        pub const out: Buf = .b;
        pub const rows: usize = m;
        pub const named_only = true;
        pub fn flops(n: f64) f64 {
            return @as(f64, m * m) * n;
        }
        pub fn sym(comptime p: Prec) []const u8 {
            return p.name ++ base;
        }
        pub const Sig = SigTri;
        pub fn lib(comptime p: Prec, f: *const SigTri(p), w: *Work(p)) void {
            const n = w.ni();
            const mi: c_int = m;
            const one = sc(p, 1);
            const t: u8 = if (!trans) 'N' else if (p.complex) 'C' else 'T';
            f(&fc.L, &fc.U, &t, &fc.N, &mi, &n, &one, w.a.ptr, &n, w.b.ptr, &mi, 1, 1, 1, 1);
        }
        pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
            const n = w.in();
            const u: usize = @intCast(n);
            const t: blas.Trans = if (!trans) .n else if (p.complex) .c else .t;
            const a = libs.matrix(Num(p), cast(p, w.a.ptr), m, m, n);
            const b = libs.matrix(Num(p), cast(p, w.b.ptr), m, n, m);
            if (solve) {
                try blas.trsm(rstd_alloc, libs.rstd_io, Num(p), .l, .u, t, .n, m, u, num(p, 1), a, u, b, m);
            } else try blas.trmm(rstd_alloc, libs.rstd_io, Num(p), .l, .u, t, .n, m, u, num(p, 1), a, u, b, m);
        }
        /// Row i of `op(A)` times column j of `x` (`m x n`, leading
        /// dimension `m`), and the size of its terms.
        fn row(comptime p: Prec, w: *const Work(p), comptime x: Buf, i: usize, j: usize) struct { Pair, f64 } {
            var s: Pair = .{ 0, 0 };
            var mag: f64 = 0;
            const lo = if (trans) 0 else i;
            const hi = if (trans) i + 1 else m;
            for (lo..hi) |k| {
                const a = if (trans) cconj(w.at(.a0, k + i * w.n)) else w.at(.a0, i + k * w.n);
                const v = w.at(x, k + j * m);
                s = cadd(s, cmul(a, v));
                mag += cmag(a) * cmag(v);
            }
            return .{ s, mag };
        }
        /// `trsm`: `op(A) X` against the right-hand sides; `trmm`: `op(A) B`.
        pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
            const k = i + j * m;
            if (solve) {
                const r = row(p, w, .b, i, j);
                const b = w.at(.b0, k);
                return .{ cdist(r[0], b), r[1] + cmag(b) };
            }
            const r = row(p, w, .b0, i, j);
            return .{ cdist(r[0], w.at(.b, k)), r[1] };
        }
    };
}
