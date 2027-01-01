//! The `lapack` entries `unmqr` and `unmlq` (`ormqr`, `ormlq` real): `gesdd`'s
//! two back-transforms on their own (`zgesdd.f`'s `ZUNMBR('Q', 'L', 'N')` and
//! `ZUNMBR('P', 'R', 'C')`), `n` reflectors on an `n x n` `C`, issue #900.
//! The reflectors are `A`'s below (`unmqr`) or right of (`unmlq`) the
//! diagonal, unit at it, each `tau` the value that makes it unitary.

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
const Restore = xr.Restore;
const Shape = xr.Shape;
const Ch = pr.Ch;
const In = pr.In;
const Work = wk.Work;

pub fn Unm(comptime lq: bool) type {
    return struct {
        pub const name = if (lq) "unmlq" else "unmqr";
        pub const shape: Shape = .mm;
        pub const restore: Restore = .{ .c = true };
        pub const out: Buf = .c;
        /// `xUNMQR`'s count for `m = n = k`: `4 n³ - 2 n³ = 2 n³`, nominal.
        pub fn flops(n: f64) f64 {
            return 2 * n * n * n;
        }
        pub fn sym(comptime p: Prec) []const u8 {
            return p.name ++ (if (p.complex) "unm" else "orm") ++ (if (lq) "lq" else "qr");
        }
        pub fn Sig(comptime p: Prec) type {
            const F = p.F;
            return fn (Ch, Ch, In, In, In, [*]F, In, [*]F, [*]F, In, [*]F, In, *c_int, usize, usize) callconv(.c) void;
        }
        /// `tau` into `u`: `2 / (1 + Σ|v|²)` for each reflector's tail.
        fn taus(comptime p: Prec, w: *Work(p)) void {
            const n = w.n;
            for (0..n) |j| {
                var s: f64 = 1;
                for (j + 1..n) |i| {
                    const v = w.at(.a0, if (lq) j + i * n else i + j * n);
                    s += v[0] * v[0] + v[1] * v[1];
                }
                const t: p.F = @floatCast(2 / s);
                if (p.complex) {
                    w.u[2 * j] = t;
                    w.u[2 * j + 1] = 0;
                } else w.u[j] = t;
            }
        }
        pub fn lib(comptime p: Prec, f: *const Sig(p), w: *Work(p)) void {
            taus(p, w);
            const n = w.ni();
            const lw = w.lw();
            const side: u8 = if (lq) 'R' else 'L';
            const trans: u8 = if (!lq) 'N' else if (p.complex) 'C' else 'T';
            f(&side, &trans, &n, &n, &n, w.a.ptr, &n, w.u.ptr, w.c.ptr, &n, w.work.ptr, &lw, &w.info, 1, 1);
        }
        pub fn rstd(comptime p: Prec, w: *Work(p)) !void {
            taus(p, w);
            const n = w.in();
            const u: usize = @intCast(n);
            const T = Num(p);
            const a = libs.matrix(T, cast(p, w.a.ptr), n, n, n);
            const tau = cast(p, w.u.ptr)[0..u];
            const c = libs.matrix(T, cast(p, w.c.ptr), n, n, n);
            if (lq) {
                try lapack.unmlq(rstd_alloc, libs.rstd_io, T, .r, if (p.complex) .c else .t, u, u, u, a, u, tau, c, u);
            } else try lapack.unmqr(rstd_alloc, libs.rstd_io, T, .l, .n, u, u, u, a, u, tau, c, u);
        }
    };
}
