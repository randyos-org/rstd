//! s390x gemv kernels: the `@Vector` ports of `kernel/zarch/`'s real ones
//! (`real.zig`), for Z13 and Z14; tests in `_test/`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const real = @import("real.zig");

pub const Core = coretypes.S390xCoreType;

/// The ports and where they serve (`KERNEL.Z13`, `KERNEL.Z14`).
pub const ports = [_]registry.Port(Core){
    .{ .module = real, .cores = &.{.z13}, .slots = &.{ .dgemv_n, .dgemv_t }, .written = .vector },
    .{ .module = real, .cores = &.{.z14}, .slots = &.{ .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t }, .written = .vector },
};

const P = registry.Ports(Core, "s390x", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
