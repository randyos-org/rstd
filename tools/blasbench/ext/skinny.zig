//! The skinny `gemv` entries of `lib3`: `y = A x` on `A`'s leading `n x k`
//! columns, `k` 1 to 32, untransposed or (conjugate) transposed, the shapes
//! of the blocked bidiagonalization's panels (`bidiag_blocked.zig`, issue
//! #1084).

const std = @import("std");
const rstd = @import("rstd");
const bb = @import("../blas_bench.zig");
const libs = @import("../libs/__root__.zig");
const xr = @import("__root__.zig");
const pr = @import("pair.zig");
const wk = @import("work.zig");

const blas = rstd.math.kernels.blas;
const Prec = bb.Prec;
const cast = libs.cast;
const Num = libs.Num;
const rstd_alloc = libs.rstd_alloc;
const Buf = xr.Buf;
const Cols = xr.Cols;
const Shape = xr.Shape;
const Ch = pr.Ch;
const In = pr.In;
const Pair = pr.Pair;
const Sc = pr.Sc;
const cadd = pr.cadd;
const cconj = pr.cconj;
const cdist = pr.cdist;
const cmag = pr.cmag;
const cmul = pr.cmul;
const num = pr.num;
const one_c = pr.one_c;
const sc = pr.sc;
const Work = wk.Work;

/// `gemv` with `alpha` 1 and `beta` 0 on `A`'s leading `n x k` (leading
/// dimension n): `x` in `b`, `y` in `c`; `A` (conjugate) transposed if
/// `trans`.
pub fn SkinnyGemv(comptime k: usize, comptime trans: bool) type {
    return struct {
        pub const name = std.fmt.comptimePrint("gemv{d}{s}", .{ k, if (trans) "c" else "n" });
        pub const shape: Shape = .mm;
        pub const out: Buf = .c;
        pub const cols: Cols = .one;
        pub const named_only = true;
        pub fn flops(n: f64) f64 {
            return 2 * @as(f64, k) * n;
        }
        pub fn sym(comptime p: Prec) []const u8 {
            return p.name ++ "gemv";
        }
        pub fn Sig(comptime p: Prec) type {
            return fn (Ch, In, In, *const Sc(p), [*]p.F, In, [*]p.F, In, *const Sc(p), [*]p.F, In, usize) callconv(.c) void;
        }
        pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
            const n = w.ni();
            const kc: c_int = k;
            const t: u8 = if (!trans) 'N' else if (p.complex) 'C' else 'T';
            const one = sc(p, 1);
            const zero = sc(p, 0);
            f(&t, &n, &kc, &one, w.a.ptr, &n, w.b.ptr, &one_c, &zero, w.c.ptr, &one_c, 1);
        }
        pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
            const n = w.in();
            const u: usize = @intCast(n);
            const t: blas.Trans = if (!trans) .n else if (p.complex) .c else .t;
            const xn: isize = if (trans) n else k;
            const yn: isize = if (trans) k else n;
            const a = libs.matrix(Num(p), cast(p, w.a.ptr), n, k, n);
            try blas.gemv(rstd_alloc, libs.rstd_io, Num(p), t, num(p, 1), a, u, libs.view(Num(p), cast(p, w.b.ptr), xn, 1).toConst(), num(p, 0), libs.view(Num(p), cast(p, w.c.ptr), yn, 1));
        }
        /// Entry i of `op(A) x`, and the size of its terms.
        pub fn residual(comptime p: Prec, w: *const Work(p), i: usize, j: usize) ?[2]f64 {
            if (j != 0 or (trans and i >= k)) return null;
            var s: Pair = .{ 0, 0 };
            var mag: f64 = 0;
            for (0..if (trans) w.n else k) |l| {
                const a = if (trans) cconj(w.at(.a0, l + i * w.n)) else w.at(.a0, i + l * w.n);
                const x = w.at(.b0, l);
                s = cadd(s, cmul(a, x));
                mag += cmag(a) * cmag(x);
            }
            return .{ cdist(s, w.at(.c, i)), mag };
        }
    };
}
