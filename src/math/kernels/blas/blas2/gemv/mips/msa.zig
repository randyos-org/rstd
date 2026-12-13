//! MIPS real `gemv` on the SIMD architecture: OpenBLAS
//! `kernel/mips/{s,d}gemv_{n,t}_msa.c` (`v0.3.34-794-gdbf2c24c9`), for the
//! cores whose `KERNEL` file names them. Multiply-adds contract by the
//! core's flags (`fma.madd`), as GCC builds the C.
//!
//! `n`: each `y[i]` takes `alpha*x[j] * a[i][j]` column by column, in order,
//! on every path, so any blocking gives its bits; upstream groups 8, 4, 2
//! and 1 columns, here 4 and 1.
//!
//! `t`: column `j`'s sum keeps one vector, lane `l` over the rows `i % W ==
//! l` of whole vectors (`x[i] * a[i][j]`), adds its lanes, then the rest of
//! the rows (`a[i][j] * x[i]`) into it; `y[j] += alpha * sum`. The lanes of
//! `sgemv_t` add as `((l0 + l1) + l2) + l3` but for the pair of columns
//! `n & 2` takes, `(l0 + l2) + (l1 + l3)`; `dgemv_t`'s as `l0 + l1`. An odd
//! last column sums every row as scalars.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");
const complex = @import("../driver_complex.zig");
const cmsa_n = @import("cmsa_n.zig");
const cmsa_t = @import("cmsa_t.zig");
const zmsa_t = @import("zmsa_t.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

pub fn Real(comptime F: type, comptime fuse: bool) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    return struct {
        inline fn madd(a: F, b: F, c: F) F {
            return fma.madd(fuse, F, a, b, c);
        }

        pub fn gemvN(m: BlasLong, n: BlasLong, _: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(types.kernelCc(F)) i32 {
            if (m < 1 or n < 1) return 0;
            const rows: usize = @intCast(m);
            const cols: usize = @intCast(n);
            const ld: usize = @intCast(lda);
            var j: usize = 0;
            while (j < cols) {
                // four columns a pass where they last
                const g: usize = if (cols - j >= 4) 4 else 1;
                var t: [4]F = undefined;
                var tv: [4]V = undefined;
                for (0..g) |c| {
                    t[c] = alpha * util.at(F, x, @as(BlasLong, @intCast(j + c)) * inc_x).*;
                    tv[c] = @splat(t[c]);
                }
                var i: usize = 0;
                if (inc_y == 1) {
                    while (i + W <= rows) : (i += W) {
                        var yv = util.load(V, y + i);
                        for (0..g) |c| yv = fma.madd(fuse, V, tv[c], util.load(V, a + (j + c) * ld + i), yv);
                        util.store(V, y + i, yv);
                    }
                }
                while (i < rows) : (i += 1) {
                    const p = util.at(F, y, @as(BlasLong, @intCast(i)) * inc_y);
                    var v = p.*;
                    for (0..g) |c| v = madd(t[c], a[(j + c) * ld + i], v);
                    p.* = v;
                }
                j += g;
            }
            return 0;
        }

        /// Column `col`'s `x . a` as the vector blocks and the scalar rows
        /// sum it; `pair`, whether it is one of the `n & 2` pair.
        fn column(rows: usize, col: [*]F, x: [*]F, inc_x: BlasLong, pair: bool) F {
            var acc: V = @splat(0);
            const nv = rows - rows % W;
            var i: usize = 0;
            while (i < nv) : (i += W) {
                var xv: V = undefined;
                if (inc_x == 1) {
                    xv = util.load(V, x + i);
                } else inline for (0..W) |l| {
                    xv[l] = util.at(F, x, @as(BlasLong, @intCast(i + l)) * inc_x).*;
                }
                acc = fma.madd(fuse, V, xv, util.load(V, col + i), acc);
            }
            var t: F = if (W == 2) acc[0] + acc[1] else if (pair) (acc[0] + acc[2]) + (acc[1] + acc[3]) else ((acc[0] + acc[1]) + acc[2]) + acc[3];
            while (i < rows) : (i += 1) t = madd(col[i], util.at(F, x, @as(BlasLong, @intCast(i)) * inc_x).*, t);
            return t;
        }

        pub fn gemvT(m: BlasLong, n: BlasLong, _: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(types.kernelCc(F)) i32 {
            if (m < 1 or n < 1) return 0;
            const rows: usize = @intCast(m);
            const cols: usize = @intCast(n);
            const ld: usize = @intCast(lda);
            // the odd last column, and the pair before it
            const odd = cols & 1;
            const pair_from = if (cols & 2 != 0) cols - odd - 2 else cols;
            for (0..cols) |j| {
                const col = a + j * ld;
                var t: F = 0;
                if (j == cols - odd and odd == 1) {
                    for (0..rows) |i| t = madd(col[i], util.at(F, x, @as(BlasLong, @intCast(i)) * inc_x).*, t);
                } else {
                    t = column(rows, col, x, inc_x, j >= pair_from);
                }
                const p = util.at(F, y, @as(BlasLong, @intCast(j)) * inc_y);
                p.* = madd(alpha, t, p.*);
            }
            return 0;
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy;
/// the complex ones are `cmsa_n.zig`'s, `cmsa_t.zig`'s and `zmsa_t.zig`'s.
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    return With(fma.fuse).entry(slot);
}

/// The same under policy `fuse`, for the tests.
pub fn With(comptime fuse: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            return switch (slot) {
                .sgemv_n => &Real(f32, fuse).gemvN,
                .sgemv_t => &Real(f32, fuse).gemvT,
                .dgemv_n => &Real(f64, fuse).gemvN,
                .dgemv_t => &Real(f64, fuse).gemvT,
                .cgemv_n, .cgemv_r, .cgemv_o, .cgemv_s, .zgemv_n, .zgemv_r, .zgemv_o, .zgemv_s => blk: {
                    const f = comptime complex.cform(slot);
                    break :blk &cmsa_n.N(if (@tagName(slot)[0] == 'c') f32 else f64, f.conj, f.xconj, fuse).k;
                },
                .cgemv_t, .cgemv_c, .cgemv_u, .cgemv_d => blk: {
                    const f = comptime complex.cform(slot);
                    break :blk &cmsa_t.T(f.conj, f.xconj, fuse).k;
                },
                .zgemv_t, .zgemv_c, .zgemv_u, .zgemv_d => blk: {
                    const f = comptime complex.cform(slot);
                    break :blk &zmsa_t.T(f.conj, f.xconj, fuse).k;
                },
                else => @compileError(@tagName(slot) ++ " is not an MSA gemv slot"),
            };
        }
    };
}
