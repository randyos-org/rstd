//! `drot` for ampere1, armv8, cortexa53, cortexa55, cortexa57, cortexa72, cortexa73, cortexa76, cortexx1, emag8180, falkor, ft2000, neoversen1, neoversen2, neoversev2, thunderx, thunderx2t99, thunderx3t110, tsv110, vortex, vortexm4, from OpenBLAS `kernel/arm64/rot.S` (`v0.3.34-794-gdbf2c24c9`); converted by `tools/blas_asm` (retired: issue #618) and maintained by hand.

/// Each function's core and variant.
pub const keys = .{
    .{ .core = .ampere1, .variant = "" },
    .{ .core = .armv8, .variant = "" },
    .{ .core = .cortexa53, .variant = "" },
    .{ .core = .cortexa55, .variant = "" },
    .{ .core = .cortexa57, .variant = "" },
    .{ .core = .cortexa72, .variant = "" },
    .{ .core = .cortexa73, .variant = "" },
    .{ .core = .cortexa76, .variant = "" },
    .{ .core = .cortexx1, .variant = "" },
    .{ .core = .emag8180, .variant = "" },
    .{ .core = .falkor, .variant = "" },
    .{ .core = .ft2000, .variant = "" },
    .{ .core = .neoversen1, .variant = "" },
    .{ .core = .neoversen2, .variant = "" },
    .{ .core = .neoversev2, .variant = "" },
    .{ .core = .thunderx, .variant = "" },
    .{ .core = .thunderx2t99, .variant = "" },
    .{ .core = .thunderx3t110, .variant = "" },
    .{ .core = .tsv110, .variant = "" },
    .{ .core = .vortex, .variant = "" },
    .{ .core = .vortexm4, .variant = "" },
};

pub const Body = struct {
    pub fn entry() callconv(.naked) void {
        asm volatile (
            \\ .macro PROLOGUE
            \\ .p2align 2
            \\ .endm
            \\ .macro INIT
            \\ ins v0.d[1], v0.d[0]
            \\ .endm
            \\ .macro INIT_F1
            \\ eor v2.16b, v2.16b, v2.16b
            \\ fsub d2, d2, d1
            \\ ins v1.d[1], v2.d[0]
            \\ .endm
            \\ .macro KERNEL_F1
            \\ ld1 {v2.d}[0], [x1]
            \\ ld1 {v2.d}[1], [x3]
            \\ ext v3.16b, v2.16b, v2.16b, #8
            \\ fmul v4.2d, v2.2d, v0.2d
            \\ fmla v4.2d, v3.2d, v1.2d
            \\ st1 {v4.d}[0], [x1], #8
            \\ st1 {v4.d}[1], [x3], #8
            \\ .endm
            \\ .macro KERNEL_INIT_F4
            \\ ins v1.d[1], v1.d[0]
            \\ .endm
            \\ .macro KERNEL_F4
            \\ ld1 {v2.2d, v3.2d}, [x1]
            \\ fmul v6.2d, v0.2d, v2.2d
            \\ fmul v7.2d, v0.2d, v3.2d
            \\ ld1 {v4.2d, v5.2d}, [x3]
            \\ fmla v6.2d, v1.2d, v4.2d
            \\ fmla v7.2d, v1.2d, v5.2d
            \\ st1 {v6.2d, v7.2d}, [x1], #32
            \\ fmul v16.2d, v0.2d, v4.2d
            \\ fmul v17.2d, v0.2d, v5.2d
            \\ fmls v16.2d, v1.2d, v2.2d
            \\ fmls v17.2d, v1.2d, v3.2d
            \\ st1 {v16.2d, v17.2d}, [x3], #32
            \\ PRFM PLDL1KEEP, [x1, #512]
            \\ PRFM PLDL1KEEP, [x3, #512]
            \\ .endm
            \\ .macro INIT_S
            \\ lsl x2, x2, #3
            \\ lsl x4, x4, #3
            \\ .endm
            \\ .macro KERNEL_S1
            \\ ld1 {v2.d}[0], [x1]
            \\ ld1 {v2.d}[1], [x3]
            \\ ext v3.16b, v2.16b, v2.16b, #8
            \\ fmul v4.2d, v2.2d, v0.2d
            \\ fmla v4.2d, v3.2d, v1.2d
            \\ st1 {v4.d}[0], [x1], x2
            \\ st1 {v4.d}[1], [x3], x4
            \\ .endm
            \\ PROLOGUE
            \\ cmp x0, xzr
            \\ ble 20008f
            \\ INIT
            \\ cmp x2, #1
            \\ bne 20004f
            \\ cmp x4, #1
            \\ bne 20004f
            \\ 20000:
            \\ asr x5, x0, #2
            \\ cmp x5, xzr
            \\ beq 20002f
            \\ KERNEL_INIT_F4
            \\ 20001:
            \\ KERNEL_F4
            \\ subs x5, x5, #1
            \\ bne 20001b
            \\ 20002:
            \\ ands x5, x0, #3
            \\ ble 20008f
            \\ INIT_F1
            \\ 20003:
            \\ KERNEL_F1
            \\ subs x5, x5, #1
            \\ bne 20003b
            \\ mov w0, wzr
            \\ ret
            \\ 20004:
            // both strides 2 (#1471): two elements a step, loaded by `ld2`, stored
            // lane by lane, so no other element is written; KERNEL_S1's products,
            // `-s` as INIT_F1 has it. The groups leave an element after them, so
            // the odd lanes read stay inside the vectors.
            \\ cmp x2, #2
            \\ ccmp x4, #2, #0, eq
            \\ bne 20030f
            \\ sub x5, x0, #1
            \\ lsr x5, x5, #1
            \\ cbz x5, 20030f
            \\ sub x0, x0, x5, lsl #1
            \\ dup v16.2d, v0.d[0]
            \\ dup v17.2d, v1.d[0]
            \\ movi v18.2d, #0
            \\ fsub v18.2d, v18.2d, v17.2d
            \\ mov x6, #16
            \\ 20031:
            \\ ld2 {v2.2d, v3.2d}, [x1]
            \\ ld2 {v4.2d, v5.2d}, [x3]
            \\ fmul v6.2d, v2.2d, v16.2d
            \\ fmla v6.2d, v4.2d, v17.2d
            \\ fmul v7.2d, v4.2d, v16.2d
            \\ fmla v7.2d, v2.2d, v18.2d
            \\ st1 {v6.d}[0], [x1], x6
            \\ st1 {v6.d}[1], [x1], x6
            \\ st1 {v7.d}[0], [x3], x6
            \\ st1 {v7.d}[1], [x3], x6
            \\ subs x5, x5, #1
            \\ bne 20031b
            \\ 20030:
            \\ INIT_S
            \\ INIT_F1
            \\ asr x5, x0, #2
            \\ cmp x5, xzr
            \\ ble 20006f
            \\ 20005:
            \\ KERNEL_S1
            \\ KERNEL_S1
            \\ KERNEL_S1
            \\ KERNEL_S1
            \\ subs x5, x5, #1
            \\ bne 20005b
            \\ 20006:
            \\ ands x5, x0, #3
            \\ ble 20008f
            \\ 20007:
            \\ KERNEL_S1
            \\ subs x5, x5, #1
            \\ bne 20007b
            \\ 20008:
            \\ mov w0, wzr
            \\ ret
            \\ .purgem PROLOGUE
            \\ .purgem INIT
            \\ .purgem INIT_F1
            \\ .purgem KERNEL_F1
            \\ .purgem KERNEL_INIT_F4
            \\ .purgem KERNEL_F4
            \\ .purgem INIT_S
            \\ .purgem KERNEL_S1
            \\
        );
    }
};
