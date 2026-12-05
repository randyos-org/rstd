//! Loongson 3A's real `gemv`: OpenBLAS `kernel/mips64/gemv_{n,t}_loongson3a.c`
//! (`v0.3.34-794-gdbf2c24c9`), for Loongson 3R3 (`KERNEL.LOONGSON3R3`).
//! Every term goes straight into `y` as `(alpha*a)*x`, its product fused into
//! the sum as GCC contracts it for the core: `n` column by column, `t` row by
//! row into `y[j]`. `alpha == 1` has its own loops, the same bits.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");
const complex = @import("../driver_complex.zig");
const zloongson3a = @import("zloongson3a.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

pub fn Real(comptime F: type, comptime fuse: bool) type {
    return struct {
        pub fn n(m: BlasLong, cols: BlasLong, _: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(types.kernelCc(F)) i32 {
            if (alpha == 0) return 0;
            var j: BlasLong = 0;
            while (j < cols) : (j += 1) {
                const xj = util.at(F, x, j * inc_x).*;
                var i: BlasLong = 0;
                while (i < m) : (i += 1) {
                    const p = util.at(F, y, i * inc_y);
                    p.* = fma.madd(fuse, F, alpha * a[@intCast(lda * j + i)], xj, p.*);
                }
            }
            return 0;
        }

        pub fn t(m: BlasLong, cols: BlasLong, _: BlasLong, alpha: F, a: [*]F, lda: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, _: [*]F) callconv(types.kernelCc(F)) i32 {
            if (alpha == 0) return 0;
            var j: BlasLong = 0;
            while (j < cols) : (j += 1) {
                const p = util.at(F, y, j * inc_y);
                var v = p.*;
                var i: BlasLong = 0;
                while (i < m) : (i += 1) v = fma.madd(fuse, F, alpha * a[@intCast(lda * j + i)], util.at(F, x, i * inc_x).*, v);
                p.* = v;
            }
            return 0;
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy;
/// the complex ones are `zloongson3a.zig`'s.
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    const fuse = fma.fuse;
    return switch (slot) {
        .sgemv_n => &Real(f32, fuse).n,
        .sgemv_t => &Real(f32, fuse).t,
        .dgemv_n => &Real(f64, fuse).n,
        .dgemv_t => &Real(f64, fuse).t,
        .cgemv_n, .cgemv_r, .cgemv_o, .cgemv_s, .cgemv_t, .cgemv_c, .cgemv_u, .cgemv_d, .zgemv_n, .zgemv_r, .zgemv_o, .zgemv_s, .zgemv_t, .zgemv_c, .zgemv_u, .zgemv_d => blk: {
            const f = comptime complex.cform(slot);
            const C = zloongson3a.Complex(if (@tagName(slot)[0] == 'c') f32 else f64, f.conj, f.xconj, fuse);
            break :blk if (f.trans) &C.t else &C.n;
        },
        else => @compileError(@tagName(slot) ++ " is not a Loongson 3A gemv slot"),
    };
}
