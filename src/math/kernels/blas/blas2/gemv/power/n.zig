//! POWER8 to 10's real `gemv_n` kernels: `kernel/power/sgemv_n.c`,
//! `dgemv_n.c` and `dgemv_n_power10.c` (`v0.3.34-794-gdbf2c24c9`), whose
//! drivers are `gemv_n_4.c`'s, so `../driver_real.zig`'s `GemvN` runs them
//! around the blocks here. `x` times `alpha` comes first in every block.

const fma = @import("../../../fma.zig");
const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const driver = @import("../driver.zig");
const real = @import("../driver_real.zig");

const BlasLong = types.BlasLong;

/// `sgemv_n.c`'s AltiVec `4x2` and `4x1`, contracted by the core's flags;
/// its `4x8` and `4x4` sum as the driver's C ones (`Fallback`).
pub fn Single(comptime fuse: bool) type {
    const V = @Vector(4, f32);
    return struct {
        pub fn sgemv_kernel_4x2(n: BlasLong, ap: [*]const [*]f32, xo: [*]f32, y: [*]f32, alpha: [*]const f32) void {
            const x0: V = @splat(xo[0] * alpha[0]);
            const x1: V = @splat(xo[1] * alpha[0]);
            var i: usize = 0;
            while (i < n) : (i += 4) {
                const s = fma.madd(fuse, V, x0, util.load(V, ap[0] + i), x1 * util.load(V, ap[1] + i));
                util.store(V, y + i, util.load(V, y + i) + s);
            }
        }

        pub fn sgemv_kernel_4x1(n: BlasLong, ap: [*]f32, xo: [*]f32, y: [*]f32, alpha: [*]const f32) void {
            const x0: V = @splat(xo[0] * alpha[0]);
            var i: usize = 0;
            while (i < n) : (i += 4) {
                util.store(V, y + i, fma.madd(fuse, V, x0, util.load(V, ap + i), util.load(V, y + i)));
            }
        }
    };
}

/// `dgemv_n`'s blocks: the assembly `4x4` (`dgemv_n_microk_power8.c`, and
/// `_power10.c`'s with its `4x8`) fuses each column into `y` in turn; the
/// `4x2` and `4x1` (C, or POWER10's AltiVec) contract by the core's flags.
pub fn Double(comptime fuse: bool) type {
    const V = @Vector(2, f64);
    return struct {
        /// `y` plus the columns `c` times `x[k]`, each fused in turn.
        inline fn columns(comptime k: usize, n: BlasLong, c: [k][*]const f64, xo: [*]f64, y: [*]f64, alpha: f64) void {
            var x: [k]V = undefined;
            inline for (0..k) |j| x[j] = @splat(xo[j] * alpha);
            var i: usize = 0;
            while (i < n) : (i += 2) {
                var v = util.load(V, y + i);
                inline for (0..k) |j| v = @mulAdd(V, util.load(V, c[j] + i), x[j], v);
                util.store(V, y + i, v);
            }
        }

        pub fn dgemv_kernel_4x8(n: BlasLong, ap: [*]const [*]f64, xo: [*]f64, y: [*]f64, lda4: BlasLong, alpha: [*]const f64) void {
            const l: usize = @intCast(lda4);
            columns(8, n, .{ ap[0], ap[1], ap[2], ap[3], ap[0] + l, ap[1] + l, ap[2] + l, ap[3] + l }, xo, y, alpha[0]);
        }

        pub fn dgemv_kernel_4x4(n: BlasLong, ap: [*]const [*]f64, xo: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            columns(4, n, .{ ap[0], ap[1], ap[2], ap[3] }, xo, y, alpha[0]);
        }

        pub fn dgemv_kernel_4x2(n: BlasLong, ap: [*]const [*]f64, xo: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            const x0: V = @splat(xo[0] * alpha[0]);
            const x1: V = @splat(xo[1] * alpha[0]);
            var i: usize = 0;
            while (i < n) : (i += 2) {
                const s = fma.madd(fuse, V, util.load(V, ap[0] + i), x0, util.load(V, ap[1] + i) * x1);
                util.store(V, y + i, util.load(V, y + i) + s);
            }
        }

        pub fn dgemv_kernel_4x1(n: BlasLong, ap: [*]f64, xo: [*]f64, y: [*]f64, alpha: [*]const f64) void {
            const x0: V = @splat(xo[0] * alpha[0]);
            var i: usize = 0;
            while (i < n) : (i += 2) {
                util.store(V, y + i, fma.madd(fuse, V, util.load(V, ap + i), x0, util.load(V, y + i)));
            }
        }
    };
}

/// `sgemv_n`'s kernel, or `dgemv_n`'s, eight columns a step on POWER10.
pub fn Kernel(comptime F: type, comptime power10: bool) driver.Kernel(if (F == f32) .sgemv_n else .dgemv_n) {
    if (F == f32) return &real.GemvN(.sgemv_n, .{ .nbmax = 4096 }, Single(fma.fuse), void, fma.fuse, void).call;
    return &real.GemvN(.dgemv_n, .{ .nbmax = 4096, .wide = power10 }, Double(fma.fuse), void, fma.fuse, void).call;
}
