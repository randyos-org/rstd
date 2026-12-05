//! Loongson 3A's complex `gemv`: OpenBLAS `kernel/mips64/zgemv_{n,t}_loongson3a.c`
//! (`v0.3.34-794-gdbf2c24c9`), for Loongson 3R3 (`KERNEL.LOONGSON3R3`).
//! Every term goes straight into `y` (`n` column by column, `t` row by row
//! into `y[j]`), products fused as GCC contracts them for the core.
//!
//! In general a term is `t = a*x` (the first product of each part fused),
//! then `y_r += t_r*ar - t_i*ai`, `y_i += t_r*ai + t_i*ar`. For `alpha == 1`
//! the contiguous loops (`y` for `n`, `x` for `t`) add the four products
//! one by one, `y_r`, `y_i`, `y_i`, `y_r`; the strided ones add each part's
//! `a*x` whole. Upstream also returns early for a zero `ar` and nonzero `ai`,
//! skipping the product (#1362); this computes it.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");

const BlasLong = types.BlasLong;

/// The kernels over floats `F` with `CONJ` and `XCONJ` as given.
pub fn Complex(comptime F: type, comptime conj: bool, comptime xconj: bool, comptime fuse: bool) type {
    return struct {
        inline fn madd(a: F, b: F, c: F) F {
            return fma.madd(fuse, F, a, b, c);
        }

        /// `a*x`'s parts by the form: `ar*xr -+ ai*xi`, `+-ar*xi +- ai*xr`.
        inline fn product(ar: F, ai: F, xr: F, xi: F) [2]F {
            return .{
                madd(ar, xr, if (conj == xconj) -(ai * xi) else ai * xi),
                madd(if (xconj) -ar else ar, xi, if (conj) -(ai * xr) else ai * xr),
            };
        }

        /// One term into `y`.
        inline fn term(y: *[2]F, one: bool, contiguous: bool, ar: F, ai: F, xr: F, xi: F, alpha_r: F, alpha_i: F) void {
            if (one and contiguous) {
                y[0] = madd(ar, xr, y[0]);
                y[1] = madd(if (conj) -ai else ai, xr, y[1]);
                y[1] = madd(if (xconj) -ar else ar, xi, y[1]);
                y[0] = madd(if (conj == xconj) -ai else ai, xi, y[0]);
            } else if (one) {
                const p = product(ar, ai, xr, xi);
                y[0] += p[0];
                y[1] += p[1];
            } else {
                const p = product(ar, ai, xr, xi);
                y[0] += madd(p[0], alpha_r, -(p[1] * alpha_i));
                y[1] += madd(p[0], alpha_i, p[1] * alpha_r);
            }
        }

        pub fn n(m: BlasLong, cols: BlasLong, _: BlasLong, alpha_r: F, alpha_i: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(.c) i32 {
            if (alpha_r == 0 and alpha_i == 0) return 0;
            const one = alpha_r == 1 and alpha_i == 0;
            var j: BlasLong = 0;
            while (j < cols) : (j += 1) {
                const xp: [*]F = @ptrCast(util.at(F, x, 2 * j * inc_x));
                const xr = xp[0];
                const xi = xp[1];
                var i: BlasLong = 0;
                while (i < m) : (i += 1) {
                    const e: usize = @intCast(2 * (lda * j + i));
                    term(@ptrCast(util.at(F, y, 2 * i * inc_y)), one, inc_y == 1, a[e], a[e + 1], xr, xi, alpha_r, alpha_i);
                }
            }
            return 0;
        }

        pub fn t(m: BlasLong, cols: BlasLong, _: BlasLong, alpha_r: F, alpha_i: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(.c) i32 {
            if (alpha_r == 0 and alpha_i == 0) return 0;
            const one = alpha_r == 1 and alpha_i == 0;
            var j: BlasLong = 0;
            while (j < cols) : (j += 1) {
                const yp: *[2]F = @ptrCast(util.at(F, y, 2 * j * inc_y));
                var i: BlasLong = 0;
                while (i < m) : (i += 1) {
                    const e: usize = @intCast(2 * (lda * j + i));
                    const xp: [*]F = @ptrCast(util.at(F, x, 2 * i * inc_x));
                    term(yp, one, inc_x == 1, a[e], a[e + 1], xp[0], xp[1], alpha_r, alpha_i);
                }
            }
            return 0;
        }
    };
}
