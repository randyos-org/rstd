//! s390x gemv kernels: the `@Vector` ports of `kernel/zarch/`'s real ones
//! (`real.zig`) and complex ones (`complex.zig`), for Z13 and Z14; tests in
//! `_test/`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const real = @import("real.zig");
const complex = @import("complex.zig");

const Slot = util.Slot;

pub const Core = coretypes.S390xCoreType;

const zgemv = [_]Slot{ .zgemv_n, .zgemv_t, .zgemv_r, .zgemv_c, .zgemv_o, .zgemv_u, .zgemv_s, .zgemv_d };
const cgemv = [_]Slot{ .cgemv_n, .cgemv_t, .cgemv_r, .cgemv_c, .cgemv_o, .cgemv_u, .cgemv_s, .cgemv_d };

/// The ports and where they serve (`KERNEL.Z13`, `KERNEL.Z14`).
pub const ports = [_]registry.Port(Core){
    .{ .module = real, .cores = &.{.z13}, .slots = &.{ .dgemv_n, .dgemv_t }, .written = .vector },
    .{ .module = real, .cores = &.{.z14}, .slots = &.{ .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t }, .written = .vector },
    .{ .module = complex, .cores = &.{ .z13, .z14 }, .slots = &zgemv, .written = .vector },
    .{ .module = complex, .cores = &.{.z14}, .slots = &cgemv, .written = .vector },
};

const P = registry.Ports(Core, "s390x", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
