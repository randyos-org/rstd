//! MIPS `cgemv_t` on the SIMD architecture: OpenBLAS `kernel/mips/cgemv_t_msa.c`
//! (`v0.3.34-794-gdbf2c24c9`), for the cores whose `KERNEL` file names it.
//! Multiply-adds contract by the core's flags (`fma.madd`), as GCC builds
//! the C: each `t OP= a*b` one fused step.
//!
//! Each column keeps a real and an imaginary vector, lane `l` over the rows
//! `i % 4 == l` of whole vectors. A block of 8 rows adds both halves' `a_r*x_r`,
//! then their `a_i*x_i`; to the imaginary sum, `a_r*x_i`, then `a_i*x_r`; a
//! block of 4 rows the same on one half. Lanes add as `((l0 + l1) + l2) + l3`,
//! but for a lone last column as `(l0 + l2) + (l1 + l3)`; the other rows
//! follow as scalars, then `y += alpha * t`.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const sums = @import("tsum.zig");

const BlasLong = types.BlasLong;
const V = @Vector(4, f32);

/// The kernel with `CONJ` and `XCONJ` as given.
pub fn T(comptime conj: bool, comptime xconj: bool, comptime fuse: bool) type {
    const S = sums.Sums(f32, conj, xconj, fuse);
    return struct {
        /// Rows `i .. i + 4 * h` of column `col` into `r` and `m`: each half's
        /// real products, then their imaginary ones.
        fn block(comptime h: usize, r: *V, m: *V, col: [*]f32, x: [*]f32, ix: BlasLong, i: usize) void {
            var ar: [h]V = undefined;
            var ai: [h]V = undefined;
            var xr: [h]V = undefined;
            var xi: [h]V = undefined;
            inline for (0..h) |q| inline for (0..4) |l| {
                const e = i + 4 * q + l;
                ar[q][l] = col[2 * e];
                ai[q][l] = col[2 * e + 1];
                const p: [*]f32 = @ptrCast(util.at(f32, x, @as(BlasLong, @intCast(e)) * ix));
                xr[q][l] = p[0];
                xi[q][l] = p[1];
            };
            inline for (0..h) |q| r.* = S.step(V, false, r.*, ar[q], xr[q]);
            inline for (0..h) |q| r.* = S.step(V, S.sub[0], r.*, ai[q], xi[q]);
            inline for (0..h) |q| m.* = S.step(V, S.sub[1], m.*, ar[q], xi[q]);
            inline for (0..h) |q| m.* = S.step(V, S.sub[2], m.*, ai[q], xr[q]);
        }

        pub fn k(m: BlasLong, n: BlasLong, _: BlasLong, alpha_r: f32, alpha_i: f32, a: [*]f32, lda: BlasLong, x: [*]f32, inc_x: BlasLong, y: [*]f32, inc_y: BlasLong, _: [*]f32) callconv(.c) i32 {
            if (m < 1 or n < 1) return 0;
            const rows: usize = @intCast(m);
            const cols: usize = @intCast(n);
            const ld: usize = @intCast(2 * lda);
            const ix = 2 * inc_x;
            const nv = rows - rows % 4;
            for (0..cols) |j| {
                const col = a + j * ld;
                var r: V = @splat(0);
                var mi: V = @splat(0);
                var i: usize = 0;
                while (i + 8 <= nv) : (i += 8) block(2, &r, &mi, col, x, ix, i);
                if (i < nv) block(1, &r, &mi, col, x, ix, i);
                var t: [2]f32 = if (cols % 2 == 1 and j == cols - 1)
                    .{ (r[0] + r[2]) + (r[1] + r[3]), (mi[0] + mi[2]) + (mi[1] + mi[3]) }
                else
                    .{ ((r[0] + r[1]) + r[2]) + r[3], ((mi[0] + mi[1]) + mi[2]) + mi[3] };
                S.rows(&t, col, x, ix, nv, rows);
                S.update(util.at(f32, y, @as(BlasLong, @intCast(j)) * 2 * inc_y), alpha_r, alpha_i, t);
            }
            return 0;
        }
    };
}
