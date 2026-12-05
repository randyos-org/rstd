//! MIPS rot kernels: the `@Vector` ports of P5600's MSA C (`../mips/msa.zig`);
//! tests in `../mips/_test/msa.zig`.

const sysinfo = @import("builtin");
const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const msa = @import("../mips/msa.zig");

pub const Core = coretypes.MipsCoreType;

/// The ports and where they serve (`KERNEL.P5600`; the MIPS64 cores' `KERNEL`
/// files are overridden by `kernel/mips64/KERNEL`'s generic C).
pub const ports = [_]registry.Port(Core){
    .{ .module = msa, .cores = &.{.p5600}, .slots = &.{ .srot_k, .drot_k, .csrot_k, .zdrot_k }, .written = .vector },
};

const P = registry.Ports(Core, if (sysinfo.target.cpu.arch.isMips64()) "mips64" else "mips", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
