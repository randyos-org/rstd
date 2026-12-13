//! What `kernel/mips/{c,z}gemv_t_msa.c` (`v0.3.34-794-gdbf2c24c9`) share:
//! the signs `OP0` to `OP5`, the scalar rows and the `alpha` step, each
//! `t OP= a*b` one fused step as GCC contracts it.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");

const BlasLong = types.BlasLong;

pub fn Sums(comptime F: type, comptime conj: bool, comptime xconj: bool, comptime fuse: bool) type {
    return struct {
        /// Whether `OP0` to `OP5` subtract.
        pub const sub = [6]bool{ conj == xconj, false, conj != xconj, !xconj, xconj, false };

        /// `c OP= a*b`.
        pub inline fn step(comptime T: type, comptime minus: bool, c: T, a: T, b: T) T {
            return fma.madd(fuse, T, if (minus) -a else a, b, c);
        }

        /// Rows `from .. to` of `col` into `t`, each `a_r*x_r`, `a_i*x_i`, then
        /// `a_r*x_i`, `a_i*x_r`.
        pub fn rows(t: *[2]F, col: [*]F, x: [*]F, ix: BlasLong, from: usize, to: usize) void {
            for (from..to) |i| {
                const p: [*]F = @ptrCast(util.at(F, x, @as(BlasLong, @intCast(i)) * ix));
                const xr = p[0];
                const xi = p[1];
                t[0] = step(F, false, t[0], col[2 * i], xr);
                t[0] = step(F, sub[0], t[0], col[2 * i + 1], xi);
                t[1] = step(F, sub[1], t[1], col[2 * i], xi);
                t[1] = step(F, sub[2], t[1], col[2 * i + 1], xr);
            }
        }

        /// `y += alpha * t` as `y_r += ar*t_r OP3 ai*t_i`, `y_i OP4 ar*t_i OP5 ai*t_r`.
        pub fn update(y: *F, ar: F, ai: F, t: [2]F) void {
            const yp: [*]F = @ptrCast(y);
            yp[0] = step(F, sub[3], step(F, false, yp[0], ar, t[0]), ai, t[1]);
            yp[1] = step(F, sub[5], step(F, sub[4], yp[1], ar, t[1]), ai, t[0]);
        }
    };
}
