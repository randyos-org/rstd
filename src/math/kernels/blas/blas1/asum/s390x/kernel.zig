//! s390x asum kernels: the `@Vector` ports of `kernel/zarch/{s,d,c,z}asum.c`
//! (`zarch.zig`), for Z13 and Z14; tests in `_test/zarch.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const zarch = @import("zarch.zig");

const Slot = util.Slot;

pub const Core = coretypes.S390xCoreType;

const Ported = struct {
    pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
        return switch (slot) {
            .sasum_k => &zarch.Sum(f32, false, true).k,
            .dasum_k => &zarch.Sum(f64, false, true).k,
            .casum_k => &zarch.Sum(f32, true, true).k,
            .zasum_k => &zarch.Sum(f64, true, true).k,
            else => @compileError(@tagName(slot) ++ " is not a zarch asum slot"),
        };
    }
};

/// The ports and where they serve (`KERNEL.Z13`, `KERNEL.Z14`).
pub const ports = [_]registry.Port(Core){
    .{ .module = Ported, .cores = &.{.z13}, .slots = &.{ .dasum_k, .zasum_k }, .written = .vector },
    .{ .module = Ported, .cores = &.{.z14}, .slots = &.{ .sasum_k, .dasum_k, .casum_k, .zasum_k }, .written = .vector },
};

const P = registry.Ports(Core, "s390x", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
