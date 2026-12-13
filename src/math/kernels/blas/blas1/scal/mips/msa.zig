//! MIPS `scal` on the SIMD architecture: OpenBLAS `kernel/mips/{s,d}scal_msa.c`
//! (`v0.3.34-794-gdbf2c24c9`), for the cores whose `KERNEL` file names them.
//!
//! A zero `alpha` with `flag` 0 (upstream's `dummy2`) stores zeros; anything
//! else multiplies, so with flag 1 a zero `alpha` gives `x * 0`: `-0` for a
//! negative `x`, NaN for NaN and infinity, where the portable kernel stores
//! `+0` and a canonical NaN. Every element is one product; the vectors take
//! pairs of them, the last `n % 8` floats or `n % 4` doubles are scalars, as
//! upstream's, so a NaN comes from the same unit (MSA or the FPU) there.
//! Upstream unrolls by 16 vectors, here by four.

const types = @import("../../../types.zig");
const util = @import("../../../util.zig");

const BlasLong = types.BlasLong;

/// `x := da*x`, the reference's kernel ABI.
pub fn Real(comptime F: type) type {
    const W = 16 / @sizeOf(F);
    const V = @Vector(W, F);
    return struct {
        pub fn k(n: BlasLong, _: BlasLong, _: BlasLong, da: F, x: [*]F, inc_x: BlasLong, _: [*]F, _: BlasLong, _: [*]F, flag: BlasLong) callconv(types.kernelCc(F)) i32 {
            if (n <= 0 or inc_x <= 0) return 0;
            const len: usize = @intCast(n);
            const zero = da == 0 and flag == 0;
            if (inc_x != 1) {
                var i: BlasLong = 0;
                while (i < n) : (i += 1) {
                    const v = util.at(F, x, i * inc_x);
                    v.* = if (zero) 0 else v.* * da;
                }
                return 0;
            }
            if (zero) {
                @memset(x[0..len], 0);
                return 0;
            }
            const dv: V = @splat(da);
            const nvec = len - len % (2 * W);
            var i: usize = 0;
            while (i + 4 * W <= nvec) : (i += 4 * W) {
                inline for (0..4) |q| util.store(V, x + i + q * W, util.load(V, x + i + q * W) * dv);
            }
            while (i < nvec) : (i += 2 * W) {
                inline for (0..2) |q| util.store(V, x + i + q * W, util.load(V, x + i + q * W) * dv);
            }
            while (i < len) : (i += 1) x[i] *= da;
            return 0;
        }
    };
}

/// The kernels by slot (`registry.Port`).
pub fn entry(comptime slot: util.Slot) util.SlotFn(slot) {
    return switch (slot) {
        .sscal_k => &Real(f32).k,
        .dscal_k => &Real(f64).k,
        else => @compileError(@tagName(slot) ++ " is not an MSA scal slot"),
    };
}
