//! MIPS dot kernels: the converted `.S` ones (`asm/`, Loongson 3A R3) and the
//! `@Vector` ports of the MSA C (`../mips/msa.zig`), for both MIPS and MIPS64;
//! tests in `../mips/_test/msa.zig`.

const sysinfo = @import("builtin");
const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const msa = @import("../mips/msa.zig");

pub const Core = coretypes.MipsCoreType;

/// The ports and where they serve (`KERNEL.P5600`, `.I6400`, `.I6500`,
/// `.P6600`, `.LOONGSON3R4`).
pub const ports = [_]registry.Port(Core){
    .{ .module = msa, .cores = &.{ .loongson3r4, .p5600, .i6400, .i6500, .p6600 }, .slots = &.{ .ddot_k, .cdotu_k, .cdotc_k, .zdotu_k, .zdotc_k }, .written = .vector },
};

const P = registry.Ports(Core, if (sysinfo.target.cpu.arch.isMips64()) "mips64" else "mips", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const has = U.has;
pub const skips = U.skips;
pub const exportCore = U.exportCore;
pub const install = U.install;
