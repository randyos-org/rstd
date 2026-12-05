//! zarch's real `gemv`: OpenBLAS `kernel/zarch/{s,d}gemv_{n,t}_4.c`
//! (`v0.3.34-794-gdbf2c24c9`), for Z13 (`dgemv`) and Z14 (both). The
//! drivers are `gemv_n_4.c`'s and `gemv_t_4.c`'s (`../driver_real.zig`),
//! `NBMAX` 2048, `sgemv_n` four columns a step; the blocks are vector asm,
//! fused by name.
//!
//! `n`: `x` times `alpha` first, then each column fused into `y` in turn.
//! `t`: 128 bytes a step, vector `q` into sum `q % s` (`s` 2, 4 and 8 for the
//! `4x4`, `4x2` and `4x1`), then 32 bytes a step into sums 0 and 1 (`dgemv`)
//! or 16 into sum 0 (`sgemv`); the sums added in order, then the lanes,
//! `l0 + l1` or `(l0 + l1) + (l2 + l3)`. `add_y` fuses `alpha` times the
//! sums into `y`.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const real = @import("../driver_real.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

/// The `n` blocks over floats `F`.
pub fn N(comptime F: type) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    return struct {
        /// `y` plus the columns `c` times `alpha*x[k]`, each fused in turn.
        fn columns(comptime k: usize, n: BlasLong, c: [k][*]const F, xo: [*]F, y: [*]F, alpha: F) void {
            var x: [k]V = undefined;
            inline for (0..k) |j| x[j] = @splat(xo[j] * alpha);
            var i: usize = 0;
            while (i < n) : (i += W) {
                var v = util.load(V, y + i);
                inline for (0..k) |j| v = @mulAdd(V, util.load(V, c[j] + i), x[j], v);
                util.store(V, y + i, v);
            }
        }

        fn n4x4(n: BlasLong, ap: [*]const [*]F, xo: [*]F, y: [*]F, alpha: [*]const F) void {
            columns(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, xo, y, alpha[0]);
        }

        fn n4x2(n: BlasLong, ap: [*]const [*]F, xo: [*]F, y: [*]F, alpha: [*]const F) void {
            columns(2, n, .{ ap[0], ap[1] }, xo, y, alpha[0]);
        }

        fn n4x1(n: BlasLong, ap: [*]F, xo: [*]F, y: [*]F, alpha: [*]const F) void {
            columns(1, n, .{ap}, xo, y, alpha[0]);
        }

        pub const sgemv_kernel_4x4 = n4x4;
        pub const sgemv_kernel_4x2 = n4x2;
        pub const sgemv_kernel_4x1 = n4x1;
        pub const dgemv_kernel_4x4 = n4x4;
        pub const dgemv_kernel_4x2 = n4x2;
        pub const dgemv_kernel_4x1 = n4x1;
    };
}

/// The `t` blocks over floats `F`, and `add_y`.
pub fn T(comptime F: type) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    // vectors a step after the 128-byte ones
    const r = if (F == f64) 2 else 1;
    return struct {
        /// Columns `c` dotted with `x` over `n` rows into `s` sums each.
        fn sums(comptime k: usize, comptime s: usize, n: BlasLong, c: [k][*]const F, x: [*]F) [k]F {
            var acc: [k][s]V = @splat(@splat(@splat(0)));
            const len: usize = @intCast(n);
            const main = len - len % (8 * W);
            var i: usize = 0;
            while (i < main) : (i += 8 * W) {
                inline for (0..8) |q| {
                    const xv = util.load(V, x + i + q * W);
                    inline for (0..k) |j| acc[j][q % s] = @mulAdd(V, xv, util.load(V, c[j] + i + q * W), acc[j][q % s]);
                }
            }
            while (i < len) : (i += r * W) {
                inline for (0..r) |q| {
                    const xv = util.load(V, x + i + q * W);
                    inline for (0..k) |j| acc[j][q] = @mulAdd(V, xv, util.load(V, c[j] + i + q * W), acc[j][q]);
                }
            }
            var out: [k]F = undefined;
            inline for (0..k) |j| {
                var t = acc[j][0];
                inline for (1..s) |q| t += acc[j][q];
                out[j] = if (W == 2) t[0] + t[1] else (t[0] + t[1]) + (t[2] + t[3]);
            }
            return out;
        }

        fn t4x4(n: BlasLong, ap: [*]const [*]F, x: [*]F, y: [*]F) void {
            y[0..4].* = sums(4, 2, n, .{ ap[0], ap[1], ap[2], ap[3] }, x);
        }

        fn t4x2(n: BlasLong, ap0: [*]F, ap1: [*]F, x: [*]F, y: [*]F) void {
            y[0..2].* = sums(2, 4, n, .{ ap0, ap1 }, x);
        }

        fn t4x1(n: BlasLong, ap: [*]F, x: [*]F, y: [*]F) void {
            y[0] = sums(1, 8, n, .{ap}, x)[0];
        }

        pub const sgemv_kernel_4x4 = t4x4;
        pub const sgemv_kernel_4x2 = t4x2;
        pub const sgemv_kernel_4x1 = t4x1;
        pub const dgemv_kernel_4x4 = t4x4;
        pub const dgemv_kernel_4x2 = t4x2;
        pub const dgemv_kernel_4x1 = t4x1;

        /// `add_y_kernel_4`: `dest += src*da`, fused; a unit stride only.
        pub fn add_y_asm(n: BlasLong, da: F, src: [*]F, dest: [*]F, _: BlasLong) void {
            for (0..@intCast(n)) |i| dest[i] = @mulAdd(F, src[i], da, dest[i]);
        }
    };
}

/// The kernels by slot, the C contracted by policy `fuse`.
pub fn Kernels(comptime fuse: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            return switch (slot) {
                .sgemv_n => &real.GemvN(.sgemv_n, .{ .nbmax = 2048, .narrow = true }, N(f32), void, fuse, void).call,
                .dgemv_n => &real.GemvN(.dgemv_n, .{ .nbmax = 2048 }, N(f64), void, fuse, void).call,
                .sgemv_t => &real.GemvT(.sgemv_t, .{ .nbmax = 2048 }, T(f32), void, fuse, void).call,
                .dgemv_t => &real.GemvT(.dgemv_t, .{ .nbmax = 2048 }, T(f64), void, fuse, void).call,
                else => @compileError(@tagName(slot) ++ " is not a zarch real gemv slot"),
            };
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy.
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    return Kernels(fma.fuse).entry(slot);
}
