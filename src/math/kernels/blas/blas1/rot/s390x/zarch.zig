//! zarch's `rot`: OpenBLAS `kernel/zarch/{s,d,c,z}rot.c` (`v0.3.34-794-gdbf2c24c9`),
//! for Z13 (`drot`, `zdrot`) and Z14 (all four). `csrot` and `zdrot` rotate
//! both parts alike, so every kernel works float by float.
//!
//! The unit block is vector asm over 256 bytes a step, fused by name:
//! `x*c` rounded, then `y*s` fused into it (`vfmadb`); `x*s` rounded, then
//! `y*c` fused minus it (`vfmsdb`). The rest and the strided loop are C,
//! `c*x + s*y` and `c*y - s*x` with the first product fused as GCC contracts
//! it (`../driver.zig`'s `rotate`). No branch on a zero `c` or `s`.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const fma = @import("../../../fma.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

/// The kernel over floats `F`, `w` floats an element (2 for `csrot`, `zdrot`).
pub fn Rot(comptime F: type, comptime w: comptime_int, comptime fuse: bool) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    // elements a block
    const B = 256 / @sizeOf(F) / w;
    return struct {
        pub fn k(n: BlasLong, x: [*]F, inc_x: BlasLong, y: [*]F, inc_y: BlasLong, c: F, s: F) callconv(types.kernelCc(F)) i32 {
            if (n <= 0) return 0;
            const len: usize = @intCast(n);
            if (inc_x == 1 and inc_y == 1) {
                const f1 = (len - len % B) * w;
                const cv: V = @splat(c);
                const sv: V = @splat(s);
                var i: usize = 0;
                while (i < f1) : (i += W) {
                    const xv = util.load(V, x + i);
                    const yv = util.load(V, y + i);
                    util.store(V, x + i, @mulAdd(V, yv, sv, xv * cv));
                    util.store(V, y + i, @mulAdd(V, yv, cv, -(xv * sv)));
                }
                for (f1..len * w) |e| kernel.rotate(F, fuse, &x[e], &y[e], c, s);
                return 0;
            }
            for (0..len) |e| {
                const ix = @as(BlasLong, @intCast(e)) * inc_x * w;
                const iy = @as(BlasLong, @intCast(e)) * inc_y * w;
                inline for (0..w) |p| kernel.rotate(F, fuse, util.at(F, x, ix + p), util.at(F, y, iy + p), c, s);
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
                .srot_k => &Rot(f32, 1, fuse).k,
                .drot_k => &Rot(f64, 1, fuse).k,
                .csrot_k => &Rot(f32, 2, fuse).k,
                .zdrot_k => &Rot(f64, 2, fuse).k,
                else => @compileError(@tagName(slot) ++ " is not a zarch rot slot"),
            };
        }
    };
}
