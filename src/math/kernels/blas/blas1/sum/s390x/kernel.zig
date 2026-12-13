//! s390x sum kernels: the `@Vector` ports of `kernel/zarch/{s,d,c,z}sum.c`
//! (`../../asum/s390x/zarch.zig`), for Z13 and Z14; tests there.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const zarch = @import("../../asum/s390x/zarch.zig");

const Slot = util.Slot;

pub const Core = coretypes.S390xCoreType;

const Ported = struct {
    pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
        return switch (slot) {
            .ssum_k => &zarch.Sum(f32, false, false).k,
            .dsum_k => &zarch.Sum(f64, false, false).k,
            .csum_k => &zarch.Sum(f32, true, false).k,
            .zsum_k => &zarch.Sum(f64, true, false).k,
            else => @compileError(@tagName(slot) ++ " is not a zarch sum slot"),
        };
    }
};

/// The ports and where they serve (`KERNEL.Z13`, `KERNEL.Z14`).
pub const ports = [_]registry.Port(Core){
    .{ .module = Ported, .cores = &.{.z13}, .slots = &.{ .dsum_k, .zsum_k }, .written = .vector },
    .{ .module = Ported, .cores = &.{.z14}, .slots = &.{ .ssum_k, .dsum_k, .csum_k, .zsum_k }, .written = .vector },
};

const P = registry.Ports(Core, "s390x", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
