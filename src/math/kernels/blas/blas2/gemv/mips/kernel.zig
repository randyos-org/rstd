//! MIPS `gemv` kernels: the `@Vector` ports of the MSA C (`msa.zig`, and the
//! complex ones it names) and Loongson 3A's C (`loongson3a.zig`), for both
//! MIPS and MIPS64. Tests live in `_test/`.

const sysinfo = @import("builtin");
const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const msa = @import("msa.zig");
const loongson3a = @import("loongson3a.zig");

pub const Core = coretypes.MipsCoreType;

const slots = [_]util.Slot{
    .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t,
    .cgemv_n, .cgemv_t, .cgemv_r, .cgemv_c,
    .cgemv_o, .cgemv_u, .cgemv_s, .cgemv_d,
    .zgemv_n, .zgemv_t, .zgemv_r, .zgemv_c,
    .zgemv_o, .zgemv_u, .zgemv_s, .zgemv_d,
};

/// The ports and where they serve: the MSA ones (`KERNEL.P5600`, `.I6400`,
/// `.I6500`, `.P6600`, `.LOONGSON3R4`), Loongson 3A's (`KERNEL.LOONGSON3R3`).
pub const ports = [_]registry.Port(Core){
    .{ .module = msa, .cores = &.{ .loongson3r4, .p5600, .i6400, .i6500, .p6600 }, .slots = &slots, .written = .vector },
    .{ .module = loongson3a, .cores = &.{.loongson3r3}, .slots = &slots, .written = .scalar },
};

const P = registry.Ports(Core, if (sysinfo.target.cpu.arch.isMips64()) "mips64" else "mips", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
