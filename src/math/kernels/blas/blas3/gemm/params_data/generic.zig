//! `generic`'s gemm blocking parameters, from OpenBLAS `v0.3.34-794-gdbf2c24c9`'s `param.h`; converted by `tools/blas_asm` (retired: issue #618) and maintained by hand. How to read it: `__root__.zig`.

const coretypes = @import("../../../cpu/coretypes.zig");
const params = @import("../params/__root__.zig");
const Table = params.Table;

/// `BUFFER_SIZE` of a core with no table of its own.
pub const generic_buffer_size: i64 = 128 << 20;

pub fn generic(core: coretypes.GenericCoreType) ?Table {
    return switch (core) {
        .generic => .{
            .s = .{ .unroll_m = 2, .unroll_n = 2, .q = .{ .fixed = 128 } },
            .d = .{ .unroll_m = 2, .unroll_n = 2, .q = .{ .fixed = 128 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2, .q = .{ .fixed = 128 } },
            .c = .{ .unroll_m = 2, .unroll_n = 2, .q = .{ .fixed = 128 } },
            .z = .{ .unroll_m = 2, .unroll_n = 2, .q = .{ .fixed = 128 } },
            .x = .{ .unroll_m = 1, .unroll_n = 1, .q = .{ .fixed = 128 } },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 12288 }, .r = .{ .fixed = 240 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .c3m = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 448 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .z3m = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 224 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .x3m = .{ .p = .{ .fixed = 112 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .symv_p = 16,
            .buffer_size = 128 << 20,
        },
    };
}

/// `DTB_DEFAULT_ENTRIES`; null where `getarch.c` has no entry for the core.
pub fn generic_dtb(core: coretypes.GenericCoreType) ?i32 {
    return switch (core) {
        .generic => 128,
    };
}

/// `BUFFER_SIZE` on alpha, which takes the generic family.
pub const alpha_buffer_size: i64 = 33554432;

/// `BUFFER_SIZE` on csky, which takes the generic family.
pub const csky_buffer_size: i64 = 33554432;

/// The generic table as a static `TARGET=GENERIC` build off x86 has it,
/// header variables at `parameter.c`'s initializers; null on x86 (`generic`).
pub fn generic_off_x86(branch: params.GenericBranch) ?Table {
    return switch (branch) {
        .x86 => null,
        .mips, .loongarch64 => .{
            .s = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 240 }, .r = .{ .fixed = 12288 } },
            .d = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 8192 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2 },
            .c = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 96 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .z = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 64 }, .q = .{ .fixed = 120 }, .r = .{ .fixed = 4096 } },
            .x = .{ .unroll_m = 1, .unroll_n = 1 },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 12288 }, .r = .{ .fixed = 240 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .c3m = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 448 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .z3m = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 224 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .x3m = .{ .p = .{ .fixed = 112 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
        .other => .{
            .s = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 128 } },
            .d = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 128 } },
            .q = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 128 } },
            .c = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 128 } },
            .z = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 128 } },
            .x = .{ .unroll_m = 1, .unroll_n = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 128 }, .r = .{ .fixed = 128 } },
            .sh = .{ .unroll_m = 8, .unroll_n = 8, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 128 }, .q = .{ .fixed = 12288 }, .r = .{ .fixed = 240 } },
            .b = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .sb = .{ .unroll_m = 8, .unroll_n = 4, .unroll_mn = 32, .align_k = 1, .p = .{ .fixed = 256 }, .q = .{ .fixed = 256 }, .r = .{ .fixed = 256 } },
            .c3m = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 448 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .z3m = .{ .unroll_m = 2, .unroll_n = 2, .p = .{ .fixed = 224 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .x3m = .{ .p = .{ .fixed = 112 }, .q = .{ .fixed = 224 }, .r = .{ .fixed = 12288 } },
            .symv_p = 16,
            .buffer_size = 32 << 20,
        },
    };
}
