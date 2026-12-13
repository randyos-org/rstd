//! MIPS `zgemv_t` on the SIMD architecture: OpenBLAS `kernel/mips/zgemv_t_msa.c`
//! (`v0.3.34-794-gdbf2c24c9`), for the cores whose `KERNEL` file names it.
//! Multiply-adds contract by the core's flags (`fma.madd`), as GCC builds
//! the C: each `t OP= a*b` one fused step.
//!
//! Column by column, on pairs of rows split into parts. Blocks of 16 rows
//! keep two sets of four sums, pairs 0, 1, 4, 5 into the first and 2, 3, 6,
//! 7 into the second: `a_r*x_r`, `a_r*x_i`, `a_i*x_i` and `a_i*x_r` each its
//! own sum, folded at the end as `s0 + ((s1 + s2) + s3)`. Then one pair of
//! sums: 8 rows take pairs 0, 2, 1, 3, each pair's four products in that
//! order; 4 rows both pairs' `a_r*x_r`, then `a_i*x_i`, and so on; 2 rows
//! one pair. The lanes add, the last odd row follows, then `y += alpha * t`.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const sums = @import("tsum.zig");

const BlasLong = types.BlasLong;
const V = @Vector(2, f64);

/// The kernel with `CONJ` and `XCONJ` as given.
pub fn T(comptime conj: bool, comptime xconj: bool, comptime fuse: bool) type {
    const S = sums.Sums(f64, conj, xconj, fuse);
    return struct {
        /// A pair of rows `i`, `i + 1`: `a_r`, `a_i`, `x_r`, `x_i`.
        fn pair(col: [*]f64, x: [*]f64, ix: BlasLong, i: usize) [4]V {
            var v: [4]V = undefined;
            inline for (0..2) |l| {
                v[0][l] = col[2 * (i + l)];
                v[1][l] = col[2 * (i + l) + 1];
                const p: [*]f64 = @ptrCast(util.at(f64, x, @as(BlasLong, @intCast(i + l)) * ix));
                v[2][l] = p[0];
                v[3][l] = p[1];
            }
            return v;
        }

        /// A pair's four products into sums `s`: `r += a_r*x_r`, `m OP1
        /// a_r*x_i`, `r2 OP0 a_i*x_i`, `m2 OP2 a_i*x_r`.
        fn four(s: *[4]V, comptime into: [4]usize, v: [4]V) void {
            s[into[0]] = S.step(V, false, s[into[0]], v[0], v[2]);
            s[into[1]] = S.step(V, S.sub[1], s[into[1]], v[0], v[3]);
            s[into[2]] = S.step(V, S.sub[0], s[into[2]], v[1], v[3]);
            s[into[3]] = S.step(V, S.sub[2], s[into[3]], v[1], v[2]);
        }

        pub fn k(m: BlasLong, n: BlasLong, _: BlasLong, alpha_r: f64, alpha_i: f64, a: [*]f64, lda: BlasLong, x: [*]f64, inc_x: BlasLong, y: [*]f64, inc_y: BlasLong, _: [*]f64) callconv(.c) i32 {
            if (m < 1 or n < 1) return 0;
            const rows: usize = @intCast(m);
            const cols: usize = @intCast(n);
            const ld: usize = @intCast(2 * lda);
            const ix = 2 * inc_x;
            for (0..cols) |j| {
                const col = a + j * ld;
                // `tp0r`, `tp0i`, `tp1r`, `tp1i`, then `tp2*`, `tp3*`
                var s: [2][4]V = @splat(@splat(@splat(0)));
                var i: usize = 0;
                if (rows >= 16) {
                    while (i + 16 <= rows) : (i += 16) {
                        inline for (0..8) |q| four(&s[(q / 2) % 2], .{ 0, 1, 2, 3 }, pair(col, x, ix, i + 2 * q));
                    }
                    inline for (0..2) |p| s[0][p] = s[0][p] + ((s[0][p + 2] + s[1][p]) + s[1][p + 2]);
                }
                if (rows & 8 != 0) {
                    inline for (.{ 0, 2, 1, 3 }) |q| four(&s[0], .{ 0, 1, 0, 1 }, pair(col, x, ix, i + 2 * q));
                    i += 8;
                }
                if (rows & 4 != 0) {
                    const v0 = pair(col, x, ix, i);
                    const v1 = pair(col, x, ix, i + 2);
                    s[0][0] = S.step(V, false, s[0][0], v0[0], v0[2]);
                    s[0][0] = S.step(V, false, s[0][0], v1[0], v1[2]);
                    s[0][0] = S.step(V, S.sub[0], s[0][0], v0[1], v0[3]);
                    s[0][0] = S.step(V, S.sub[0], s[0][0], v1[1], v1[3]);
                    s[0][1] = S.step(V, S.sub[1], s[0][1], v0[0], v0[3]);
                    s[0][1] = S.step(V, S.sub[1], s[0][1], v1[0], v1[3]);
                    s[0][1] = S.step(V, S.sub[2], s[0][1], v0[1], v0[2]);
                    s[0][1] = S.step(V, S.sub[2], s[0][1], v1[1], v1[2]);
                    i += 4;
                }
                if (rows & 2 != 0) {
                    const v = pair(col, x, ix, i);
                    s[0][0] = S.step(V, false, s[0][0], v[0], v[2]);
                    s[0][0] = S.step(V, S.sub[0], s[0][0], v[1], v[3]);
                    s[0][1] = S.step(V, S.sub[1], s[0][1], v[0], v[3]);
                    s[0][1] = S.step(V, S.sub[2], s[0][1], v[1], v[2]);
                    i += 2;
                }
                var t: [2]f64 = .{ s[0][0][0] + s[0][0][1], s[0][1][0] + s[0][1][1] };
                S.rows(&t, col, x, ix, i, rows);
                S.update(util.at(f64, y, @as(BlasLong, @intCast(j)) * 2 * inc_y), alpha_r, alpha_i, t);
            }
            return 0;
        }
    };
}
