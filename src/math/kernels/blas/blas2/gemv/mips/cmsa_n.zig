//! MIPS complex `gemv_n` on the SIMD architecture: OpenBLAS
//! `kernel/mips/{c,z}gemv_n_msa.c` (`v0.3.34-794-gdbf2c24c9`), for the cores
//! whose `KERNEL` file names them. Multiply-adds contract by the core's
//! flags (`fma.madd`), as GCC builds the C: each `y OP= a*b` one fused step.
//!
//! Columns go by 4, 2 and 1, each scaled first, `alpha*x` as `ar*xr OP3
//! ai*xi`, `ar*xi OP4 ai*xr`. On rows in whole vectors (`16 / @sizeOf(F)`
//! complex numbers, split into parts) `y_r` takes the group's `t_r*a_r`, then
//! its `t_i*a_i`; `y_i` its `t_r*a_i`, then its `t_i*a_r`. The other rows
//! take each column's two terms in turn. `cgemv` runs a lone column on
//! scalars throughout; it scales `x` in vectors only by 4, `zgemv` by 4 and 2.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");

const BlasLong = types.BlasLong;

/// The kernel over floats `F`, with `CONJ` and `XCONJ` as given.
pub fn N(comptime F: type, comptime conj: bool, comptime xconj: bool, comptime fuse: bool) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    // whether `OP0` to `OP4` subtract
    const sub = [5]bool{ conj == xconj, conj, xconj, !xconj, xconj };
    return struct {
        /// `c OP= a*b`, fused as GCC contracts it.
        inline fn step(comptime T: type, comptime minus: bool, c: T, a: T, b: T) T {
            return fma.madd(fuse, T, if (minus) -a else a, b, c);
        }

        /// `a*b OP p`, the first product fused, as GCC contracts it.
        inline fn first(comptime T: type, comptime minus: bool, a: T, b: T, p: T) T {
            return fma.madd(fuse, T, a, b, if (minus) -p else p);
        }

        /// `alpha*x` for columns `j ..` of a group of `g`, in vectors where
        /// upstream scales them so.
        fn scaled(comptime g: usize, x: [*]F, ix: BlasLong, j: usize, ar: F, ai: F) [2][4]F {
            var t: [2][4]F = undefined;
            if (g % W == 0) {
                inline for (0..g / W) |h| {
                    var xr: V = undefined;
                    var xi: V = undefined;
                    inline for (0..W) |l| {
                        const p: [*]F = @ptrCast(util.at(F, x, @as(BlasLong, @intCast(j + h * W + l)) * ix));
                        xr[l] = p[0];
                        xi[l] = p[1];
                    }
                    const avr: V = @splat(ar);
                    const avi: V = @splat(ai);
                    const tr = first(V, sub[3], avr, xr, avi * xi);
                    const ti = first(V, sub[4], avr, xi, avi * xr);
                    inline for (0..W) |l| {
                        t[0][h * W + l] = tr[l];
                        t[1][h * W + l] = ti[l];
                    }
                }
            } else inline for (0..g) |c| {
                const p: [*]F = @ptrCast(util.at(F, x, @as(BlasLong, @intCast(j + c)) * ix));
                const xr = p[0];
                const xi = p[1];
                t[0][c] = first(F, sub[3], ar, xr, ai * xi);
                t[1][c] = first(F, sub[4], ar, xi, ai * xr);
            }
            return t;
        }

        fn group(comptime g: usize, rows: usize, a: [*]F, ld: usize, x: [*]F, ix: BlasLong, y: [*]F, iy: BlasLong, j: usize, ar: F, ai: F) void {
            const t = scaled(g, x, ix, j, ar, ai);
            var i: usize = 0;
            if (!(F == f32 and g == 1)) {
                var tr: [g]V = undefined;
                var ti: [g]V = undefined;
                inline for (0..g) |c| {
                    tr[c] = @splat(t[0][c]);
                    ti[c] = @splat(t[1][c]);
                }
                while (i + W <= rows) : (i += W) {
                    var yr: V = undefined;
                    var yi: V = undefined;
                    var sr: [g]V = undefined;
                    var si: [g]V = undefined;
                    inline for (0..W) |l| {
                        const p: [*]F = @ptrCast(util.at(F, y, @as(BlasLong, @intCast(i + l)) * iy));
                        yr[l] = p[0];
                        yi[l] = p[1];
                        inline for (0..g) |c| {
                            sr[c][l] = a[(j + c) * ld + 2 * (i + l)];
                            si[c][l] = a[(j + c) * ld + 2 * (i + l) + 1];
                        }
                    }
                    inline for (0..g) |c| yr = step(V, false, yr, tr[c], sr[c]);
                    inline for (0..g) |c| yr = step(V, sub[0], yr, ti[c], si[c]);
                    inline for (0..g) |c| yi = step(V, sub[1], yi, tr[c], si[c]);
                    inline for (0..g) |c| yi = step(V, sub[2], yi, ti[c], sr[c]);
                    inline for (0..W) |l| {
                        const p: [*]F = @ptrCast(util.at(F, y, @as(BlasLong, @intCast(i + l)) * iy));
                        p[0] = yr[l];
                        p[1] = yi[l];
                    }
                }
            }
            while (i < rows) : (i += 1) {
                const p: [*]F = @ptrCast(util.at(F, y, @as(BlasLong, @intCast(i)) * iy));
                var r0 = p[0];
                var r1 = p[1];
                inline for (0..g) |c| {
                    r0 = step(F, false, r0, t[0][c], a[(j + c) * ld + 2 * i]);
                    r0 = step(F, sub[0], r0, t[1][c], a[(j + c) * ld + 2 * i + 1]);
                }
                inline for (0..g) |c| {
                    r1 = step(F, sub[1], r1, t[0][c], a[(j + c) * ld + 2 * i + 1]);
                    r1 = step(F, sub[2], r1, t[1][c], a[(j + c) * ld + 2 * i]);
                }
                p[0] = r0;
                p[1] = r1;
            }
        }

        pub fn k(m: BlasLong, n: BlasLong, _: BlasLong, alpha_r: F, alpha_i: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(.c) i32 {
            if (m < 1 or n < 1) return 0;
            const rows: usize = @intCast(m);
            const cols: usize = @intCast(n);
            const ld: usize = @intCast(2 * lda);
            var j: usize = 0;
            while (cols - j >= 4) : (j += 4) group(4, rows, a, ld, x, 2 * inc_x, y, 2 * inc_y, j, alpha_r, alpha_i);
            if (cols - j >= 2) {
                group(2, rows, a, ld, x, 2 * inc_x, y, 2 * inc_y, j, alpha_r, alpha_i);
                j += 2;
            }
            if (cols > j) group(1, rows, a, ld, x, 2 * inc_x, y, 2 * inc_y, j, alpha_r, alpha_i);
            return 0;
        }
    };
}
