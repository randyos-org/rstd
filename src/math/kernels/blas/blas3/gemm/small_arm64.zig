//! `vortexm4`'s small-matrix kernels (`kernel/arm64/gemm_small_kernel_{nn,nt,tn,tt}_neon.c`
//! over `gemm_small_kernel_neon.h`, with `B0`; `v0.3.34-794-gdbf2c24c9`,
//! BSD-3-Clause, the OpenBLAS Project) on 128-bit `@Vector`s: blocks of `C`
//! in registers, no packing, `alpha` on `op(B)` before the products as the
//! reference has it. Complex keeps the generic ones, as upstream (issue #589).

const types = @import("../../types.zig");
const gk = @import("kernel/__root__.zig");
const small_kernel = @import("small_kernel.zig");

const BlasLong = types.BlasLong;

/// The small kernels of `T`: NEON's for real `T`, the generic ones for complex.
pub fn Kernels(comptime T: type, comptime geo: gk.Geometry) type {
    return if (comptime types.isComplex(T)) small_kernel.Kernels(T, geo) else Neon(T);
}

/// `sk_gemm_n` (`nn`, `nt`), `sk_gemm_tn` and `sk_gemm_tt`.
pub fn Neon(comptime T: type) type {
    const cc = types.kernelCc(T);
    // `SK_NV`: a NEON register's lanes; blocks of `SK_MR = 2 nv` rows, `SK_NR = 4` columns
    const nv: usize = 16 / @sizeOf(T);
    const V = @Vector(nv, T);
    return struct {
        pub fn gemm_small_kernel_nn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmN(false, .of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_nt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmN(true, .of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_tn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmTn(.of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_tt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmTt(.of(m, n, k, a, lda, alpha, b, ldb, beta, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_nn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmN(false, .of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_nt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmN(true, .of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_tn(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmTn(.of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }
        pub fn gemm_small_kernel_b0_tt(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, c: [*]T, ldc: BlasLong) callconv(cc) i32 {
            gemmTt(.of(m, n, k, a, lda, alpha, b, ldb, 0, c, ldc));
            return 0;
        }

        /// One call's operands; `a`, `b` and `c` move to the block at hand.
        const Ops = struct {
            m: usize,
            n: usize,
            k: usize,
            a: [*]const T,
            lda: usize,
            alpha: T,
            b: [*]const T,
            ldb: usize,
            beta: T,
            c: [*]T,
            ldc: usize,

            fn of(m: BlasLong, n: BlasLong, k: BlasLong, a: [*]T, lda: BlasLong, alpha: T, b: [*]T, ldb: BlasLong, beta: T, c: [*]T, ldc: BlasLong) Ops {
                return .{ .m = @intCast(m), .n = @intCast(n), .k = @intCast(k), .a = a, .lda = @intCast(lda), .alpha = alpha, .b = b, .ldb = @intCast(ldb), .beta = beta, .c = c, .ldc = @intCast(ldc) };
            }
        };

        inline fn load(p: [*]const T) V {
            return p[0..nv].*;
        }

        inline fn splat(x: T) V {
            return @splat(x);
        }

        /// `s + beta*c`, `beta` zero adding a zero (`s + (beta == 0 ? 0 : beta * c)`).
        inline fn plusBetaC(s: T, beta: T, c: T) T {
            return if (beta == 0) s + 0 else gk.madd(T, 1, beta, c, s);
        }

        /// `sk_blk`: `mv` vectors of rows by `nr` columns at `o`'s `a`, `b`,
        /// `c`; the block's first `skip` rows keep their `C`.
        fn block(comptime tb: bool, comptime mv: usize, comptime nr: usize, skip: usize, o: Ops) void {
            @setEvalBranchQuota(100_000);
            const va = splat(o.alpha);
            const vb = splat(o.beta);
            var acc: [nr][mv]V = @splat(@splat(splat(0)));
            var l: usize = 0;
            if (!tb) {
                // `B(l, j)` at `b[l + j ldb]`: `nv` depth steps a load of each column
                while (l + nv <= o.k) : (l += nv) {
                    var bv: [nr]V = undefined;
                    inline for (0..nr) |j| bv[j] = load(o.b + l + j * o.ldb) * va;
                    inline for (0..nv) |t| {
                        var av: [mv]V = undefined;
                        inline for (0..mv) |h| av[h] = load(o.a + (l + t) * o.lda + h * nv);
                        inline for (0..nr) |j| inline for (0..mv) |h| {
                            acc[j][h] = gk.madd(T, nv, av[h], splat(bv[j][t]), acc[j][h]);
                        };
                    }
                }
            } else if (nr == 4) {
                // `B(l, j)` at `b[j + l ldb]`: one depth step's four columns in `4 / nv` loads
                while (l < o.k) : (l += 1) {
                    var av: [mv]V = undefined;
                    inline for (0..mv) |h| av[h] = load(o.a + l * o.lda + h * nv);
                    var bv: [4 / nv]V = undefined;
                    inline for (0..4 / nv) |q| bv[q] = load(o.b + l * o.ldb + q * nv) * va;
                    inline for (0..4) |j| inline for (0..mv) |h| {
                        acc[j][h] = gk.madd(T, nv, av[h], splat(bv[j / nv][j % nv]), acc[j][h]);
                    };
                }
            }
            const sl: usize = if (tb) o.ldb else 1;
            const sj: usize = if (tb) 1 else o.ldb;
            while (l < o.k) : (l += 1) {
                var av: [mv]V = undefined;
                inline for (0..mv) |h| av[h] = load(o.a + l * o.lda + h * nv);
                inline for (0..nr) |j| {
                    const bj = splat(o.alpha * o.b[l * sl + j * sj]);
                    inline for (0..mv) |h| acc[j][h] = gk.madd(T, nv, av[h], bj, acc[j][h]);
                }
            }
            inline for (0..nr) |j| inline for (0..mv) |h| {
                const ch = o.c + j * o.ldc + h * nv;
                const r = if (o.beta == 0) acc[j][h] else gk.madd(T, nv, load(ch), vb, acc[j][h]);
                if (skip == 0) {
                    ch[0..nv].* = r;
                } else {
                    const w: [nv]T = r;
                    for (skip..nv) |i| ch[i] = w[i];
                }
            };
        }

        /// `sk_rows`: fewer rows than a vector, as loops.
        fn rows(comptime tb: bool, nr: usize, o: Ops) void {
            const sl: usize = if (tb) o.ldb else 1;
            const sj: usize = if (tb) 1 else o.ldb;
            for (0..nr) |j| for (0..o.m) |i| {
                var s: T = 0;
                for (0..o.k) |l| s = gk.madd(T, 1, o.a[i + l * o.lda], o.alpha * o.b[l * sl + j * sj], s);
                const p = &o.c[i + j * o.ldc];
                p.* = plusBetaC(s, o.beta, p.*);
            };
        }

        /// `sk_col`: blocks of two vectors of rows, then one, then the row
        /// tail as a block overlapping the one before.
        fn column(comptime tb: bool, comptime nr: usize, o: Ops) void {
            var i: usize = 0;
            while (i + 2 * nv <= o.m) : (i += 2 * nv) block(tb, 2, nr, 0, at(o, i));
            if (i + nv <= o.m) {
                block(tb, 1, nr, 0, at(o, i));
                i += nv;
            }
            if (i < o.m) {
                if (o.m >= nv) block(tb, 1, nr, nv - (o.m - i), at(o, o.m - nv)) else rows(tb, nr, o);
            }
        }

        /// `o` from row `i` of `A` and `C`.
        fn at(o: Ops, i: usize) Ops {
            var r = o;
            r.a = o.a + i;
            r.c = o.c + i;
            return r;
        }

        /// `o` from column `j` of `op(B)` and `C`.
        fn colAt(comptime tb: bool, o: Ops, j: usize) Ops {
            var r = o;
            r.b = o.b + j * (if (tb) 1 else o.ldb);
            r.c = o.c + j * o.ldc;
            return r;
        }

        /// `sk_gemm_n`: `C = alpha A op(B) + beta C`, four columns at a time.
        fn gemmN(comptime tb: bool, o: Ops) void {
            var j: usize = 0;
            while (j + 4 <= o.n) : (j += 4) column(tb, 4, colAt(tb, o, j));
            switch (o.n - j) {
                inline 1...3 => |nr| column(tb, nr, colAt(tb, o, j)),
                else => {},
            }
        }

        /// `vaddvq`: the lanes added in pairs.
        inline fn addv(v: V) T {
            return if (nv == 2) v[0] + v[1] else (v[0] + v[1]) + (v[2] + v[3]);
        }

        /// `sk_dot`: `r` rows by `nr` columns of `C = alpha A^T B + beta C`,
        /// dots along the contiguous depth.
        fn dot(comptime r: usize, comptime nr: usize, o: Ops) void {
            @setEvalBranchQuota(100_000);
            var acc: [r][nr]V = @splat(@splat(splat(0)));
            var l: usize = 0;
            while (l + nv <= o.k) : (l += nv) {
                var av: [r]V = undefined;
                var bv: [nr]V = undefined;
                inline for (0..r) |x| av[x] = load(o.a + x * o.lda + l);
                inline for (0..nr) |j| bv[j] = load(o.b + j * o.ldb + l);
                inline for (0..r) |x| inline for (0..nr) |j| {
                    acc[x][j] = gk.madd(T, nv, av[x], bv[j], acc[x][j]);
                };
            }
            inline for (0..r) |x| inline for (0..nr) |j| {
                var s = addv(acc[x][j]);
                // pointer offsets, not `0 * lda + q` (issue #487, MIPS R6)
                const ar = o.a + x * o.lda;
                const bc = o.b + j * o.ldb;
                for (l..o.k) |q| s = gk.madd(T, 1, ar[q], bc[q], s);
                const p = &(o.c + j * o.ldc)[x];
                p.* = plusBetaC(o.alpha * s, o.beta, p.*);
            };
        }

        /// `sk_dot_rows`: four rows at a time, then the rest.
        fn dotRows(comptime nr: usize, o: Ops) void {
            var i: usize = 0;
            while (i + 4 <= o.m) : (i += 4) dot(4, nr, rowAt(o, i));
            switch (o.m - i) {
                inline 1...3 => |r| dot(r, nr, rowAt(o, i)),
                else => {},
            }
        }

        /// `o` from row `i` of `op(A) = A^T` and of `C`.
        fn rowAt(o: Ops, i: usize) Ops {
            var r = o;
            r.a = o.a + i * o.lda;
            r.c = o.c + i;
            return r;
        }

        /// `sk_gemm_tn`: `C = alpha A^T B + beta C`.
        fn gemmTn(o: Ops) void {
            var j: usize = 0;
            while (j + 4 <= o.n) : (j += 4) dotRows(4, colAt(false, o, j));
            switch (o.n - j) {
                inline 1...3 => |nr| dotRows(nr, colAt(false, o, j)),
                else => {},
            }
        }

        /// `sk_gemm_tt`: `C = alpha A^T B^T + beta C`, as loops.
        fn gemmTt(o: Ops) void {
            for (0..o.n) |j| for (0..o.m) |i| {
                var s: T = 0;
                for (0..o.k) |l| s = gk.madd(T, 1, o.a[l + i * o.lda], o.b[j + l * o.ldb], s);
                const p = &o.c[i + j * o.ldc];
                p.* = plusBetaC(o.alpha * s, o.beta, p.*);
            };
        }
    };
}
