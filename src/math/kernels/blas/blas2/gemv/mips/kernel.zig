//! MIPS `gemv` kernels: the `@Vector` ports of the MSA C (`msa.zig`), for
//! both MIPS and MIPS64. Tests live in `_test/msa.zig`.

const sysinfo = @import("builtin");
const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const msa = @import("msa.zig");

pub const Core = coretypes.MipsCoreType;

/// The ports and where they serve (`KERNEL.P5600`, `.I6400`, `.I6500`,
/// `.P6600`, `.LOONGSON3R4`).
pub const ports = [_]registry.Port(Core){
    .{ .module = msa, .cores = &.{ .loongson3r4, .p5600, .i6400, .i6500, .p6600 }, .slots = &.{ .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t }, .written = .vector },
};

const P = registry.Ports(Core, if (sysinfo.target.cpu.arch.isMips64()) "mips64" else "mips", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
