//! MIPS `rot` on the SIMD architecture: OpenBLAS `kernel/mips/{s,d,c,z}rot_msa.c`
//! (`v0.3.34-794-gdbf2c24c9`), for P5600 (`KERNEL.P5600`). `csrot` and
//! `zdrot` rotate both parts alike, so every kernel works float by float.
//!
//! Upstream branches on `c` and `s`: both zero stores `+0`; `s == 0` scales,
//! `c*x` and `c*y`; `c == 0` gives `s*y` and `-(s*x)`, but only on unit
//! strides, and for `zrot` on both; anything else is `c*x + s*y` and
//! `c*y - s*x` with the first product fused, as GCC contracts it
//! (`../driver.zig`'s `rotate`). `c == s == 1` has its own loop of `x + y`
//! and `y - x`, the same bits. The portable kernel takes the general
//! formula for all, so a zero `c` or `s` meets `-0` and `0*inf` there.
//! A NaN's payload may come from the FPU where upstream's comes from MSA.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

/// The kernel over floats `F`, `w` floats an element (2 for `csrot`, `zdrot`);
/// `all_zero_c`, whether the strided path also takes the `c == 0` branch.
pub fn Rot(comptime F: type, comptime w: comptime_int, comptime all_zero_c: bool, comptime fuse: bool) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    return struct {
        const Case = enum { zero, scale, swap, general };

        inline fn one(comptime case: Case, x: *F, y: *F, c: F, s: F) void {
            switch (case) {
                .zero => {
                    x.* = 0;
                    y.* = 0;
                },
                .scale => {
                    x.* = c * x.*;
                    y.* = c * y.*;
                },
                .swap => {
                    const xv = x.*;
                    x.* = s * y.*;
                    y.* = -(s * xv);
                },
                .general => kernel.rotate(F, fuse, x, y, c, s),
            }
        }

        inline fn vec(comptime case: Case, x: [*]F, y: [*]F, c: V, s: V) void {
            const xv = util.load(V, x);
            const yv = util.load(V, y);
            const r: [2]V = switch (case) {
                .zero => .{ @splat(0), @splat(0) },
                .scale => .{ c * xv, c * yv },
                .swap => .{ s * yv, -(s * xv) },
                .general => .{ fma.madd(fuse, V, c, xv, s * yv), fma.madd(fuse, V, c, yv, -(s * xv)) },
            };
            util.store(V, x, r[0]);
            util.store(V, y, r[1]);
        }

        fn run(comptime case: Case, n: usize, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, c: F, s: F) void {
            const len = n * w;
            if (inc_x == 1 and inc_y == 1) {
                const cv: V = @splat(c);
                const sv: V = @splat(s);
                var i: usize = 0;
                while (i + W <= len) : (i += W) vec(case, x + i, y + i, cv, sv);
                while (i < len) : (i += 1) one(case, &x[i], &y[i], c, s);
                return;
            }
            for (0..n) |e| {
                const ix = @as(BlasLong, @intCast(e)) * inc_x * w;
                const iy = @as(BlasLong, @intCast(e)) * inc_y * w;
                inline for (0..w) |p| one(case, util.at(F, x, ix + p), util.at(F, y, iy + p), c, s);
            }
        }

        pub fn k(n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, c: F, s: F) callconv(types.kernelCc(F)) i32 {
            if (n <= 0) return 0;
            const len: usize = @intCast(n);
            const unit = inc_x == 1 and inc_y == 1;
            if (c == 0 and s == 0) {
                run(.zero, len, x, inc_x, y, inc_y, c, s);
            } else if (s == 0) {
                run(.scale, len, x, inc_x, y, inc_y, c, s);
            } else if (c == 0 and (unit or all_zero_c)) {
                run(.swap, len, x, inc_x, y, inc_y, c, s);
            } else {
                run(.general, len, x, inc_x, y, inc_y, c, s);
            }
            return 0;
        }
    };
}

/// The kernels by slot (`registry.Port`), contracted by the build's policy.
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    return With(fma.fuse).entry(slot);
}

/// The same under policy `fuse`, for the tests.
pub fn With(comptime fuse: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            return switch (slot) {
                .srot_k => &Rot(f32, 1, false, fuse).k,
                .drot_k => &Rot(f64, 1, false, fuse).k,
                .csrot_k => &Rot(f32, 2, false, fuse).k,
                .zdrot_k => &Rot(f64, 2, true, fuse).k,
                else => @compileError(@tagName(slot) ++ " is not an MSA rot slot"),
            };
        }
    };
}
