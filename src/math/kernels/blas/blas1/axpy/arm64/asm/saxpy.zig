//! `saxpy` for ampere1, armv8, armv8sve, armv9sme, cortexa510, cortexa53, cortexa55, cortexa57, cortexa710, cortexa72, cortexa73, cortexa76, cortexx1, cortexx2, emag8180, falkor, ft2000, neoversen1, neoversen2, neoversev2, thunderx, thunderx2t99, thunderx3t110, tsv110, vortex, vortexm4, from OpenBLAS `kernel/arm64/axpy.S` (`v0.3.34-794-gdbf2c24c9`); converted by `tools/blas_asm` (retired: issue #618) and maintained by hand.

/// Each function's core and variant.
pub const keys = .{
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
            \\ ldr s1, [x3], #4
            \\ ldr s2, [x5]
            \\ fmadd s2, s1, s0, s2
            \\ str s2, [x5], #4
            \\ .endm
            \\ .macro KERNEL_F4
            \\ ld1 {v1.4s}, [x3], #16
            \\ ld1 {v2.4s}, [x5]
            \\ fmla v2.4s, v1.4s, v0.s[0]
            \\ st1 {v2.4s}, [x5], #16
            \\ .endm
            \\ .macro KERNEL_F8
            \\ ld1 {v1.4s, v2.4s}, [x3], #32
            \\ ld1 {v3.4s, v4.4s}, [x5]
            \\ fmla v3.4s, v1.4s, v0.s[0]
            \\ fmla v4.4s, v2.4s, v0.s[0]
            \\ st1 {v3.4s, v4.4s}, [x5], #32
            \\ PRFM PLDL1KEEP, [x3, #512]
            \\ PRFM PLDL1KEEP, [x5, #512]
            \\ .endm
            \\ .macro INIT_S
            \\ lsl x4, x4, #2
            \\ lsl x6, x6, #2
            // four a step at fixed offsets, plain loads and stores (#1471)
            \\ add x7, x4, x4
            \\ add x8, x7, x4
            \\ lsl x9, x4, #2
            \\ add x10, x6, x6
            \\ add x11, x10, x6
            \\ lsl x12, x6, #2
            \\ .endm
            \\ .macro KERNEL_S1
            \\ ld1 {v1.s}[0], [x3], x4
            \\ ldr s2, [x5]
            \\ fmadd s2, s1, s0, s2
            \\ st1 {v2.s}[0], [x5], x6
            \\ .endm
            \\ .macro KERNEL_S4
            \\ ldr s1, [x3]
            \\ ldr s2, [x3, x4]
            \\ ldr s3, [x3, x7]
            \\ ldr s4, [x3, x8]
            \\ add x3, x3, x9
            \\ ldr s16, [x5]
            \\ ldr s17, [x5, x6]
            \\ ldr s18, [x5, x10]
            \\ ldr s19, [x5, x11]
            \\ fmadd s16, s1, s0, s16
            \\ fmadd s17, s2, s0, s17
            \\ fmadd s18, s3, s0, s18
            \\ fmadd s19, s4, s0, s19
            \\ str s16, [x5]
            \\ str s17, [x5, x6]
            \\ str s18, [x5, x10]
            \\ str s19, [x5, x11]
            \\ add x5, x5, x12
            \\ .endm
            \\ PROLOGUE
            \\ cmp x0, xzr
            \\ ble 20008f
            \\ cmp x4, #1
            \\ bne 20004f
            \\ cmp x6, #1
            \\ bne 20004f
            \\ 20000:
            \\ asr x1, x0, #3
            \\ cmp x1, xzr
            \\ beq 20002f
            \\ 20001:
            \\ KERNEL_F8
            \\ subs x1, x1, #1
            \\ bne 20001b
            \\ 20002:
            \\ ands x1, x0, #7
            \\ ble 20008f
            \\ 20003:
            \\ KERNEL_F1
            \\ subs x1, x1, #1
            \\ bne 20003b
            \\ mov w0, wzr
            \\ ret
            \\ 20004:
            \\ INIT_S
            // a zero stride takes the one-element loop, whose steps alias
            \\ mov x1, x0
            \\ cbz x6, 20007f
            \\ asr x1, x0, #2
            \\ cmp x1, xzr
            \\ ble 20006f
            \\ 20005:
            \\ KERNEL_S4
            \\ subs x1, x1, #1
            \\ bne 20005b
            \\ 20006:
            \\ ands x1, x0, #3
            \\ ble 20008f
            \\ 20007:
            \\ KERNEL_S1
            \\ subs x1, x1, #1
            \\ bne 20007b
            \\ 20008:
            \\ mov w0, wzr
            \\ ret
            \\ .purgem PROLOGUE
            \\ .purgem KERNEL_F1
            \\ .purgem KERNEL_F4
            \\ .purgem KERNEL_F8
            \\ .purgem INIT_S
            \\ .purgem KERNEL_S1
            \\ .purgem KERNEL_S4
            \\
        );
    }
};
