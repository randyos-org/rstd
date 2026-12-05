//! power gemv kernels: the converted `.S` kernels (`asm/`); the real ports
//! on POWER8 to 10 (`n.zig`, `t.zig`); and the half-precision ports there:
//! `sbgemv_n_vsx.c`, `sbgemv_t_vsx.c`, `sbgemv_n_power10.c` and
//! `sbgemv_t_power10.c` as `vector.Half`, which keeps the portable kernels'
//! bits where upstream's `alpha*x` first, fused sums and MMA round as they
//! do. The complex slots take `vector.zig`'s kernels through the registry's
//! `vector_rule`. Tests of the real ports live in `_test/power.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const vector = @import("../../../vector.zig");
const n = @import("n.zig");
const t = @import("t.zig");

const Slot = util.Slot;

pub const Core = coretypes.PowerCoreType;

/// POWER8 and 9's real kernels, or POWER10's.
pub fn Real(comptime power10: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            return switch (slot) {
                .sgemv_n => n.Kernel(f32, power10),
                .dgemv_n => n.Kernel(f64, power10),
                .sgemv_t => t.Kernel(f32, power10),
                .dgemv_t => t.Kernel(f64, power10),
                else => @compileError(@tagName(slot) ++ " is not a ported real gemv slot"),
            };
        }
    };
}

const real_slots = [_]Slot{ .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t };

/// The ports and where they serve (`KERNEL.<CORE>`'s `[SD]GEMV[NT]KERNEL`
/// and `SBGEMV?KERNEL`).
pub const ports = [_]registry.Port(Core){
    .{ .module = vector.ported, .cores = &.{ .power8, .power9, .power10 }, .slots = &.{ .sbgemv_n, .sbgemv_t }, .written = .vector },
    .{ .module = Real(false), .cores = &.{ .power8, .power9 }, .slots = &real_slots, .written = .vector },
    .{ .module = Real(true), .cores = &.{.power10}, .slots = &real_slots, .written = .vector },
};

const P = registry.Ports(Core, "power", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const ported = U.ported;
pub const has = U.has;
pub const exportCore = U.exportCore;
pub const install = U.install;
