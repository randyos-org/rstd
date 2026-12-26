//! What every SME2 `asm` block of the `vortexm4` object shares (`gemm`'s
//! `kernel.zig`, `gemv`'s `blas2/gemv/sme2/`): each commits a caller's lazy
//! ZA save, enters streaming mode and leaves it, so no compiled code runs
//! streaming.

const std = @import("std");

/// What the blocks overwrite: streaming mode's entry and exit clear every
/// vector and predicate register.
pub const clobbers: std.lang.assembly.Clobbers = .{ .x1 = true, .x2 = true, .x3 = true, .x4 = true, .x5 = true, .x6 = true, .x7 = true, .x8 = true, .x9 = true, .x10 = true, .x11 = true, .x12 = true, .x13 = true, .x14 = true, .x15 = true, .x16 = true, .x17 = true, .x19 = true, .x20 = true, .x21 = true, .x22 = true, .x23 = true, .x24 = true, .x25 = true, .z0 = true, .z1 = true, .z2 = true, .z3 = true, .z4 = true, .z5 = true, .z6 = true, .z7 = true, .z8 = true, .z9 = true, .z10 = true, .z11 = true, .z12 = true, .z13 = true, .z14 = true, .z15 = true, .z16 = true, .z17 = true, .z18 = true, .z19 = true, .z20 = true, .z21 = true, .z22 = true, .z23 = true, .z24 = true, .z25 = true, .z26 = true, .z27 = true, .z28 = true, .z29 = true, .z30 = true, .z31 = true, .d8 = true, .d9 = true, .d10 = true, .d11 = true, .d12 = true, .d13 = true, .d14 = true, .d15 = true, .p0 = true, .p1 = true, .p2 = true, .p3 = true, .p4 = true, .p5 = true, .p6 = true, .p7 = true, .p8 = true, .p9 = true, .p10 = true, .p11 = true, .p12 = true, .p13 = true, .p14 = true, .p15 = true, .ffr = true, .nzcv = true, .fpsr = true, .memory = true };

/// The caller's ZA under a lazy save goes to its buffer first
/// (AAPCS64's SME support routine `__arm_tpidr2_save`), then
/// streaming mode. Uses `x12` to `x15`.
pub const enter = "mrs x13, tpidr2_el0\ncbz x13, 1f\nldr x14, [x13]\nldrh w15, [x13, #8]\ncbz x14, 2f\nmov w12, #0\n3:\ncmp w12, w15\nb.hs 2f\nstr za[w12, 0], [x14]\naddsvl x14, x14, #1\nadd w12, w12, #1\nb 3b\n2:\nmsr tpidr2_el0, xzr\n1:\nsmstart\n";

/// One line of `asm` text.
pub fn line(comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.comptimePrint(fmt ++ "\n", args);
}
