//! WebAssembly `gemv` kernels: `sgemv` and `dgemv` on SIMD128 (`simd.zig`,
//! `kernel/wasm/gemv_n.c` and `gemv_t.c`); the complex ones upstream names
//! there are `../riscv64/zgemv_[nt].c`'s plain loops, which the portable
//! kernels are. Tests live in `_test/wasm.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const registry = @import("../../../registry.zig");
const util = @import("../../../util.zig");
const simd = @import("simd.zig");

const Slot = util.Slot;

pub const Core = coretypes.WasmCoreType;

/// The SIMD128 kernels by slot.
pub const Ported = struct {
    pub fn entry(comptime slot: Slot) util.SlotFn(slot) {
        return switch (slot) {
            .sgemv_n => &simd.Real(f32).gemvN,
            .sgemv_t => &simd.Real(f32).gemvT,
            .dgemv_n => &simd.Real(f64).gemvN,
            .dgemv_t => &simd.Real(f64).gemvT,
            else => @compileError(@tagName(slot) ++ " is not a ported gemv slot"),
        };
    }
};

/// The ports and where they serve (`KERNEL.WASM128_GENERIC`'s `[SD]GEMV[NT]KERNEL`).
pub const ports = [_]registry.Port(Core){
    .{ .module = Ported, .cores = &.{.wasm128_generic}, .slots = &.{ .sgemv_n, .sgemv_t, .dgemv_n, .dgemv_t }, .written = .vector },
};

const P = registry.Ports(Core, "wasm", &ports);

pub const hasSlot = P.hasSlot;
pub const has = P.has;
pub const exportCore = P.exportCore;
pub const install = P.install;
