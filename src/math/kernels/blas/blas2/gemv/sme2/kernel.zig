//! `vortexm4`'s real `gemv` kernels in upstream's clang build
//! (`KERNEL.VORTEXM4`'s `[SD]GEMV[NT]KERNEL`): `n.zig` and `t.zig`, the
//! `vortexm4` object's port (`registry.Port`). Tests in `_test/sme2.zig`.

const util = @import("../../../util.zig");
const n = @import("n.zig");
const t = @import("t.zig");

const Slot = util.Slot;

/// The kernel of `slot`.
pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
    return switch (slot) {
        .sgemv_n => &n.GemvN(f32).call,
        .dgemv_n => &n.GemvN(f64).call,
        .sgemv_t => &t.GemvT(f32).call,
        .dgemv_t => &t.GemvT(f64).call,
        else => @compileError("no SME2 kernel for " ++ @tagName(slot)),
    };
}
