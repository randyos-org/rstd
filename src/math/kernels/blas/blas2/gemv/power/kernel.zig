//! power gemv kernels: the converted `.S` kernels (`asm/`), and the
//! half-precision ports on POWER8 to 10: `sbgemv_n_vsx.c`, `sbgemv_t_vsx.c`,
//! `sbgemv_n_power10.c` and `sbgemv_t_power10.c` as `vector.Half`, which
//! keeps the portable kernels' bits where upstream's `alpha*x` first, fused
//! sums and MMA round as they do. The other gemv slots take `vector.zig`'s
//! kernels through the registry's `vector_rule`. Tests live in
//! `gemv/__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const vector = @import("../../../vector.zig");

pub const Core = coretypes.PowerCoreType;

/// The ports and where they serve (`KERNEL.<CORE>`'s `SBGEMV?KERNEL`).
pub const ports = [_]registry.Port(Core){
    .{ .module = vector.ported, .cores = &.{ .power8, .power9, .power10 }, .slots = &.{ .sbgemv_n, .sbgemv_t }, .written = .vector },
};

const P = registry.Ports(Core, "power", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const ported = U.ported;
pub const has = U.has;
pub const exportCore = U.exportCore;
pub const install = U.install;
