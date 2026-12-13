//! zarch's complex `scal`: OpenBLAS `kernel/zarch/{c,z}scal.c`
//! (`v0.3.34-794-gdbf2c24c9`), for Z13 (`zscal`) and Z14 (both). The files
//! turn contraction off, so each part is two rounded products and an add:
//! `ar*xr - ai*xi`, `ar*xi + ai*xr` (the vector block's `x*ar + swapped(x)*
//! (-ai, ai)`, the same bits). A zero `alpha` with `flag` 0 stores zeros;
//! the C's branches on zero or special parts take the full product here, as
//! the x86_64 drivers do (#231). `sscal.c` and `dscal.c` give the portable
//! kernel's bits, so they stay portable.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");
const kernel = @import("../driver.zig");

const BlasLong = types.BlasLong;
const Slot = util.Slot;

/// The kernel over complex numbers of `F`s.
pub fn Complex(comptime F: type) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    // each number's parts swapped (`verllg`, `vpdi`)
    const swap: @Vector(W, i32) = if (W == 4) .{ 1, 0, 3, 2 } else .{ 1, 0 };
    return struct {
        pub fn k(n: BlasLong, _: BlasLong, _: BlasLong, da_r: F, da_i: F, x: [*]F, inc_x: BlasLong, _: [*]F, _: BlasLong, _: [*]F, flag: BlasLong) callconv(.c) i32 {
            const zero = da_r == 0 and da_i == 0 and flag == 0;
            var j: BlasLong = 0;
            if (inc_x == 1 and !zero and n > 0) {
                const r: V = @splat(da_r);
                var im: V = undefined;
                inline for (0..W) |l| im[l] = if (l % 2 == 0) -da_i else da_i;
                const len: usize = @intCast(2 * n);
                var f: usize = 0;
                while (f + W <= len) : (f += W) {
                    const v = util.load(V, x + f);
                    util.store(V, x + f, v * r + @shuffle(F, v, undefined, swap) * im);
                }
                j = @intCast(f / 2);
            }
            while (j < n) : (j += 1) {
                const p: [*]F = @ptrCast(util.at(F, x, 2 * j * inc_x));
                if (zero) {
                    p[0] = 0;
                    p[1] = 0;
                } else kernel.product(F, da_r, da_i, &p[0], &p[1]);
            }
            return 0;
        }
    };
}

/// The kernels by slot (`registry.Port`).
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    return switch (slot) {
        .cscal_k => &Complex(f32).k,
        .zscal_k => &Complex(f64).k,
        else => @compileError(@tagName(slot) ++ " is not a zarch complex scal slot"),
    };
}
