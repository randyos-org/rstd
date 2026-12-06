//! zarch's `dot`: OpenBLAS `kernel/zarch/{d,c,z}dot.c` (`v0.3.34-794-gdbf2c24c9`),
//! for Z13 (`d`, `z`) and Z14 (`d`, `c`, `z`). `sdot.c` and `dsdot.c` stay
//! routed: rstd's `sdot` sums in `f64` (`vector.routed`).
//!
//! The blocks are vector asm, fused by name (`vfmadb`, `vfmasb`): 128 bytes a
//! step, eight 16-byte vectors. `ddot` takes vector `q` into sum `q`, the sums
//! added in order, then the lanes. The complex ones take vector `q` into sum
//! `q % 4`, with `x*y` and `swapped(x)*y` beside each other, the sums added as
//! `((s0 + s2) + s4) + s6` by pairs of registers, `cdot`'s lanes `l0 + l2` and
//! `l1 + l3` (`vrepg`). The C around them contracts by the core's flags as GCC
//! does: each `d OP= a*b` fused into `d`, `ddot`'s strided `m1 + m3` with the
//! first product fused.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

/// `ddot.c` under policy `fuse`.
pub fn Ddot(comptime fuse: bool) type {
    const V = @Vector(2, f64);
    return struct {
        /// `ddot_kernel_16`: `n` a multiple of 16.
        fn block(n: usize, x: [*]f64, y: [*]f64) f64 {
            var a: [8]V = @splat(@splat(0));
            var i: usize = 0;
            while (i < n) : (i += 16) {
                inline for (0..8) |q| a[q] = @mulAdd(V, util.load(V, x + i + 2 * q), util.load(V, y + i + 2 * q), a[q]);
            }
            var s = a[0];
            inline for (1..8) |q| s += a[q];
            return s[0] + s[1];
        }

        pub fn k(n: BlasLong, x: [*]f64, inc_x: BlasLong, y: [*]f64, inc_y: BlasLong) callconv(.c) f64 {
            if (n <= 0) return 0;
            const len: usize = @intCast(n);
            if (inc_x == 1 and inc_y == 1) {
                const n1 = len & ~@as(usize, 15);
                var dot: f64 = 0;
                if (n1 != 0) dot = block(n1, x, y);
                for (n1..len) |i| dot = fma.madd(fuse, f64, y[i], x[i], dot);
                return dot;
            }
            const S = struct {
                fn yx(p: [*]f64, q: [*]f64, iy: BlasLong, ix: BlasLong) [2]f64 {
                    return .{ util.at(f64, p, iy).*, util.at(f64, q, ix).* };
                }
            };
            var t1: f64 = 0;
            var t2: f64 = 0;
            var i: BlasLong = 0;
            while (i + 4 <= n) : (i += 4) {
                const e = [4][2]f64{ S.yx(y, x, i * inc_y, i * inc_x), S.yx(y, x, (i + 1) * inc_y, (i + 1) * inc_x), S.yx(y, x, (i + 2) * inc_y, (i + 2) * inc_x), S.yx(y, x, (i + 3) * inc_y, (i + 3) * inc_x) };
                // `temp1 += m1 + m3`: GCC fuses `m1`'s product, then adds
                t1 += fma.madd(fuse, f64, e[0][0], e[0][1], e[2][0] * e[2][1]);
                t2 += fma.madd(fuse, f64, e[1][0], e[1][1], e[3][0] * e[3][1]);
            }
            while (i < n) : (i += 1) {
                const e = S.yx(y, x, i * inc_y, i * inc_x);
                t1 = fma.madd(fuse, f64, e[0], e[1], t1);
            }
            return t1 + t2;
        }
    };
}

/// `cdot_kernel_16` (`F` is `f32`) and `zdot_kernel_8` (`f64`) as the driver
/// takes them (`../driver.zig`): `cdot`'s four sums in its first and fifth
/// pairs (`dot[0] += dot[2]` adds zero there).
pub fn Block(comptime F: type) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    // each number's parts swapped (`verllg`, `vpdi`)
    const swap: @Vector(W, i32) = if (W == 4) .{ 1, 0, 3, 2 } else .{ 1, 0 };
    return struct {
        pub fn run(n1: BlasLong, x: [*]F, y: [*]F) [if (F == f32) 8 else 4]F {
            var d: [4]V = @splat(@splat(0));
            var dd: [4]V = @splat(@splat(0));
            const n: usize = @intCast(2 * n1);
            var i: usize = 0;
            while (i < n) : (i += 8 * W) {
                inline for (0..8) |q| {
                    const vx = util.load(V, x + i + W * q);
                    const vy = util.load(V, y + i + W * q);
                    d[q % 4] = @mulAdd(V, vx, vy, d[q % 4]);
                    dd[q % 4] = @mulAdd(V, @shuffle(F, vx, undefined, swap), vy, dd[q % 4]);
                }
            }
            const s = ((d[0] + d[1]) + d[2]) + d[3];
            const t = ((dd[0] + dd[1]) + dd[2]) + dd[3];
            // re*re, im*im, re*im, im*re
            if (W == 2) return .{ s[0], s[1], t[1], t[0] };
            return .{ s[0] + s[2], s[1] + s[3], 0, 0, t[1] + t[3], t[0] + t[2], 0, 0 };
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy.
pub fn entry(comptime slot: Slot) kernel.Kernel(slot) {
    return With(fma.fuse).entry(slot);
}

/// The same under policy `fuse`, for the tests.
pub fn With(comptime fuse: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) kernel.Kernel(slot) {
            return switch (slot) {
                .ddot_k => &Ddot(fuse).k,
                .cdotu_k, .cdotc_k => wrap(slot, kernel.Driver(slot, 16, Block(f32), fuse)),
                .zdotu_k, .zdotc_k => wrap(slot, kernel.Driver(slot, 8, Block(f64), fuse)),
                else => @compileError(@tagName(slot) ++ " is not a zarch dot slot"),
            };
        }
    };
}

fn wrap(comptime slot: Slot, comptime Impl: type) kernel.Kernel(slot) {
    const E = kernel.form(slot).E;
    return &struct {
        fn f(n: BlasLong, x: [*]E, incx: BlasLong, y: [*]E, incy: BlasLong) callconv(.c) kernel.form(slot).R {
            return Impl.call(n, x, incx, y, incy);
        }
    }.f;
}
