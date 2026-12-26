//! s390x dot kernels: the `@Vector` ports of `kernel/zarch/{d,c,z}dot.c`
//! (`zarch.zig`), for Z13 and Z14; tests in `_test/zarch.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const zarch = @import("zarch.zig");

pub const Core = coretypes.S390xCoreType;

/// The ports and where they serve (`KERNEL.Z13`, `KERNEL.Z14`).
pub const ports = [_]registry.Port(Core){
    .{ .module = zarch, .cores = &.{.z13}, .slots = &.{ .ddot_k, .zdotu_k, .zdotc_k }, .written = .vector },
    .{ .module = zarch, .cores = &.{.z14}, .slots = &.{ .ddot_k, .cdotu_k, .cdotc_k, .zdotu_k, .zdotc_k }, .written = .vector },
};

const P = registry.Ports(Core, "s390x", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
