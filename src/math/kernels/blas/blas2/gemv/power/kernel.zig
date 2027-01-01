//! power gemv kernels: the converted `.S` kernels (`asm/`); the ports on
//! POWER8 to 10, real (`n.zig`, `t.zig`) and complex (`cn.zig`, `ct.zig`);
//! and the half-precision ports there: `sbgemv_n_vsx.c`, `sbgemv_t_vsx.c`,
//! `sbgemv_n_power10.c` and `sbgemv_t_power10.c` as `vector.Half`, which
//! keeps the portable kernels' bits where upstream's `alpha*x` first, fused
//! sums and MMA round as they do. Tests of the ports live in `_test/`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const vector = @import("../../../vector/__root__.zig");
const n = @import("n.zig");
const t = @import("t.zig");
const cn = @import("cn.zig");
const ct = @import("ct.zig");

const Slot = util.Slot;

pub const Core = coretypes.PowerCoreType;

/// POWER8 and 9's kernels, or POWER10's.
pub fn Ported(comptime power10: bool) type {
    return struct {
        pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
            return switch (slot) {
                .sgemv_n => n.Kernel(f32, power10),
                .dgemv_n => n.Kernel(f64, power10),
                .sgemv_t => t.Kernel(f32, power10),
                .dgemv_t => t.Kernel(f64, power10),
                .cgemv_n, .cgemv_r, .cgemv_o, .cgemv_s, .zgemv_n, .zgemv_r, .zgemv_o, .zgemv_s => cn.Kernel(slot, power10),
                .cgemv_t, .cgemv_c, .cgemv_u, .cgemv_d, .zgemv_t, .zgemv_c, .zgemv_u, .zgemv_d => ct.Kernel(slot, power10),
                else => @compileError(@tagName(slot) ++ " is not a ported gemv slot"),
            };
        }
    };
}

const gemv_slots = [_]Slot{
    .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t,
    .cgemv_n, .cgemv_t, .cgemv_r, .cgemv_c,
    .cgemv_o, .cgemv_u, .cgemv_s, .cgemv_d,
    .zgemv_n, .zgemv_t, .zgemv_r, .zgemv_c,
    .zgemv_o, .zgemv_u, .zgemv_s, .zgemv_d,
};

/// The ports and where they serve (`KERNEL.<CORE>`'s `[SDCZ]GEMV[NT]KERNEL`
/// and `SBGEMV?KERNEL`).
pub const ports = [_]registry.Port(Core){
    .{ .module = vector.ported, .cores = &.{ .power8, .power9, .power10 }, .slots = &.{ .sbgemv_n, .sbgemv_t }, .written = .vector },
    .{ .module = Ported(false), .cores = &.{ .power8, .power9 }, .slots = &gemv_slots, .written = .vector },
    .{ .module = Ported(true), .cores = &.{.power10}, .slots = &gemv_slots, .written = .vector },
};

const P = registry.Ports(Core, "power", &ports);
const A = registry.Kernels(Core, @import("asm/__root__.zig"));

const U = registry.Union(Core, .{ A, P });
pub const hasSlot = U.hasSlot;
pub const ported = U.ported;
pub const has = U.has;
pub const exportCore = U.exportCore;
pub const install = U.install;
