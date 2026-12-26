//! `sscal` for a64fx, ampere1, armv8, armv8sve, armv9sme, cortexa510, cortexa53, cortexa55, cortexa57, cortexa710, cortexa72, cortexa73, cortexa76, cortexx1, cortexx2, emag8180, falkor, ft2000, neoversen1, neoversen2, neoversev1, neoversev2, thunderx, thunderx2t99, thunderx3t110, tsv110, vortex, vortexm4, from OpenBLAS `kernel/arm64/scal.S` (`v0.3.34-794-gdbf2c24c9`); converted by `tools/blas_asm` (retired: issue #618) and maintained by hand.

/// Each function's core and variant.
pub const keys = .{
    .{ .core = .a64fx, .variant = "" },
    .{ .core = .ampere1, .variant = "" },
    .{ .core = .armv8, .variant = "" },
    .{ .core = .armv8sve, .variant = "" },
    .{ .core = .armv9sme, .variant = "" },
    .{ .core = .cortexa510, .variant = "" },
    .{ .core = .cortexa53, .variant = "" },
    .{ .core = .cortexa55, .variant = "" },
    .{ .core = .cortexa57, .variant = "" },
    .{ .core = .cortexa710, .variant = "" },
    .{ .core = .cortexa72, .variant = "" },
    .{ .core = .cortexa73, .variant = "" },
    .{ .core = .cortexa76, .variant = "" },
    .{ .core = .cortexx1, .variant = "" },
    .{ .core = .cortexx2, .variant = "" },
    .{ .core = .emag8180, .variant = "" },
    .{ .core = .falkor, .variant = "" },
    .{ .core = .ft2000, .variant = "" },
    .{ .core = .neoversen1, .variant = "" },
    .{ .core = .neoversen2, .variant = "" },
    .{ .core = .neoversev1, .variant = "" },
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
            \\ .macro KERNEL_F1
            \\ ldr s1, [x3]
            \\ fmul s1, s1, s0
            \\ str s1, [x3], #4
            \\ .endm
            \\ .macro KERNEL_INIT_F8
            \\ ins v0.s[1], v0.s[0]
            \\ ins v0.s[2], v0.s[0]
            \\ ins v0.s[3], v0.s[0]
            \\ .endm
            \\ .macro KERNEL_F8
            \\ ld1 {v1.4s, v2.4s}, [x3]
            \\ fmul v1.4s, v1.4s, v0.4s
            \\ fmul v2.4s, v2.4s, v0.4s
            \\ st1 {v1.4s, v2.4s}, [x3], #32
            \\ PRFM PLDL1KEEP, [x3, #1024]
            \\ .endm
            \\ .macro INIT_S
            \\ lsl x4, x4, #2
            // four a step at fixed offsets, not a chain of adds (#1471)
            \\ add x6, x4, x4
            \\ add x7, x6, x4
            \\ lsl x8, x4, #2
            \\ .endm
            \\ .macro KERNEL_S1
            \\ ldr s1, [x3]
            \\ fmul s1, s1, s0
            \\ st1 {v1.s}[0], [x3], x4
            \\ .endm
            \\ .macro KERNEL_S4
            \\ ldr s1, [x3]
            \\ ldr s2, [x3, x4]
            \\ ldr s3, [x3, x6]
            \\ ldr s4, [x3, x7]
            \\ fmul s1, s1, s0
            \\ fmul s2, s2, s0
            \\ fmul s3, s3, s0
            \\ fmul s4, s4, s0
            \\ str s1, [x3]
            \\ str s2, [x3, x4]
            \\ str s3, [x3, x6]
            \\ str s4, [x3, x7]
            \\ add x3, x3, x8
            \\ .endm
            \\ PROLOGUE
            \\ cmp x0, xzr
            \\ ble 20009f
            \\ ldr x9, [sp]
            \\ cmp x9, #1
            \\ beq 20000f
            \\ fcmp s0, #0.0
            \\ beq 20010f
            \\ 20000:
            \\ cmp x4, #1
            \\ bne 20005f
            \\ 20001:
            \\ asr x1, x0, #3
            \\ cmp x1, xzr
            \\ beq 20003f
            \\ KERNEL_INIT_F8
            \\ 20002:
            \\ KERNEL_F8
            \\ subs x1, x1, #1
            \\ bne 20002b
            \\ 20003:
            \\ ands x1, x0, #7
            \\ ble 20009f
            \\ 20004:
            \\ KERNEL_F1
            \\ subs x1, x1, #1
            \\ bne 20004b
            \\ mov w0, wzr
            \\ ret
            \\ 20005:
            \\ INIT_S
            \\ mov x5, x3
            // a zero stride takes the one-element loop, whose steps alias
            \\ mov x1, x0
            \\ cbz x4, 20008f
            \\ asr x1, x0, #2
            \\ cmp x1, xzr
            \\ ble 20007f
            \\ 20006:
            \\ KERNEL_S4
            \\ subs x1, x1, #1
            \\ bne 20006b
            \\ 20007:
            \\ ands x1, x0, #3
            \\ ble 20009f
            \\ 20008:
            \\ KERNEL_S1
            \\ subs x1, x1, #1
            \\ bne 20008b
            \\ 20009:
            \\ mov w0, wzr
            \\ ret
            \\ 20010:
            // zero at unit stride: 8 a store pair, not a lane a store (#1453)
            \\ cmp x4, #1
            \\ bne 20013f
            \\ KERNEL_INIT_F8
            \\ asr x1, x0, #3
            \\ cbz x1, 20015f
            \\ 20014:
            \\ stp q0, q0, [x3], #32
            \\ subs x1, x1, #1
            \\ bne 20014b
            \\ 20015:
            \\ ands x1, x0, #7
            \\ ble 20009b
            \\ 20016:
            \\ str s0, [x3], #4
            \\ subs x1, x1, #1
            \\ bne 20016b
            \\ mov w0, wzr
            \\ ret
            \\ 20013:
            \\ INIT_S
            \\ 20011:
            \\ st1 {v0.s}[0], [x3], x4
            \\ subs x0, x0, #1
            \\ bne 20011b
            \\ mov w0, wzr
            \\ ret
            \\ .purgem PROLOGUE
            \\ .purgem KERNEL_F1
            \\ .purgem KERNEL_INIT_F8
            \\ .purgem KERNEL_F8
            \\ .purgem INIT_S
            \\ .purgem KERNEL_S1
            \\ .purgem KERNEL_S4
            \\
        );
    }
};
