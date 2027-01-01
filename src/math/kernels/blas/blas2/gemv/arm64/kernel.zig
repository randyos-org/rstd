//! arm64 gemv kernels: the converted `.S` kernels (`asm/`), and the
//! half-precision ports on the BF16 cores: `sbgemv_n_neon.c`,
//! `sbgemv_t_bfdot.c` and `bgemv_n_sve_v3x4.c` as `vector.Half`, which keeps
//! the portable kernels' bits where upstream's BFDOT and BFMLAL round as
//! they do; and `vortexm4`'s SME2 real kernels (`../sme2/`), which the
//! `@Vector` kernels leave in place. The other gemv slots take
//! `vector.zig`'s kernels through the registry's `vector_rule`. Tests live
//! in `gemv/__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const vector = @import("../../../vector/__root__.zig");
const sme2 = @import("../sme2/kernel.zig");

pub const Core = coretypes.Arm64CoreType;

/// The ports and where they serve (`KERNEL.<CORE>`'s `SBGEMV?KERNEL`, `BGEMV?KERNEL`,
/// `vortexm4`'s `[SD]GEMV[NT]KERNEL`).
pub const ports = [_]registry.Port(Core){
    .{ .module = vector.ported, .cores = &.{ .neoversen2, .neoversev1, .neoversev2 }, .slots = &.{ .sbgemv_n, .sbgemv_t, .bgemv_n, .bgemv_t }, .written = .vector },
    .{ .module = sme2, .cores = &.{.vortexm4}, .slots = &.{ .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t }, .written = .assembly },
};

const P = registry.Ports(Core, "arm64", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const ported = U.ported;
pub const has = U.has;
pub const exportCore = U.exportCore;
pub const install = U.install;
