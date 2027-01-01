//! `riscv64`'s gemm blocking parameters, from OpenBLAS `v0.3.34-794-gdbf2c24c9`'s `param.h`; converted by `tools/blas_asm` (retired: issue #618) and maintained by hand. How to read it: `__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const params = @import("../params/__root__.zig");
const Table = params.Table;

/// `BUFFER_SIZE` of a core with no table of its own.
pub const riscv64_buffer_size: i64 = 32 << 20;

pub fn riscv64(core: coretypes.RiscvCoreType) ?Table {
    return switch (core) {
        .riscv64_generic => .{
            .s = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .d = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 8192 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2 },
            .c = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 96 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .z = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 64 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .x = .{ .unroll_m = 2, .unroll_n = 2 },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 12288 }, .r = .{ .fixed = 240 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .align_ = 16383,
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
        .riscv64_zvl128b => .{
            .s = .{ .unroll_m = 8, .unroll_n = 8, .p = .{ .fixed = 128 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .d = .{ .unroll_m = 8, .unroll_n = 4, .p = .{ .fixed = 128 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 8192 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2 },
            .c = .{ .unroll_m = 8, .unroll_n = 4, .p = .{ .fixed = 96 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .z = .{ .unroll_m = 4, .unroll_n = 4, .p = .{ .fixed = 64 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .x = .{ .unroll_m = 2, .unroll_n = 2 },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .align_ = 16383,
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
        .riscv64_zvl256b => .{
            .s = .{ .unroll_m = 16, .unroll_n = 8, .p_base = 128, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 16384 } },
            .d = .{ .unroll_m = 8, .unroll_n = 8, .p_base = 64, .p = .{ .fixed = 64 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 8192 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2 },
            .c = .{ .unroll_m = 8, .unroll_n = 8, .p_base = 64, .p = .{ .fixed = 64 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 8192 } },
            .z = .{ .unroll_m = 8, .unroll_n = 4, .p_base = 64, .p = .{ .fixed = 64 }, .q = .{ .fixed = 64 }, .r = .{ .fixed = 4096 } },
            .x = .{ .unroll_m = 2, .unroll_n = 2 },
            .sh = .{ .unroll_m = 16, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 16384 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 16, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 16384 } },
            .align_ = 16383,
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
        .c910v => .{
            .s = .{ .unroll_m = 16, .unroll_n = 4, .p = .{ .fixed = 160 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .d = .{ .unroll_m = 8, .unroll_n = 4, .p = .{ .fixed = 160 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 8192 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2 },
            .c = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 96 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .z = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 64 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .x = .{ .unroll_m = 2, .unroll_n = 2 },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 12288 }, .r = .{ .fixed = 240 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .align_ = 16383,
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
        .u74 => .{
            .s = .{ .unroll_m = 4, .unroll_n = 4, .p = .{ .fixed = 128 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .d = .{ .unroll_m = 4, .unroll_n = 4, .p = .{ .fixed = 128 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 8192 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2 },
            .c = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 96 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .z = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 64 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .x = .{ .unroll_m = 2, .unroll_n = 2 },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 12288 }, .r = .{ .fixed = 240 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .align_ = 16383,
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
        .x280 => null,
    };
}

/// `DTB_DEFAULT_ENTRIES`; null where `getarch.c` has no entry for the core.
pub fn riscv64_dtb(core: coretypes.RiscvCoreType) ?i32 {
    return switch (core) {
        .riscv64_generic, .riscv64_zvl128b, .riscv64_zvl256b, .c910v, .u74 => 128,
        .x280 => null,
    };
}
