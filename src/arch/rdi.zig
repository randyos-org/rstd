//! Architectures and register codes of RDI files: `rstd.arch`'s from
//! RDI's. Ported from the RAD Debugger's `arch/rdi/arch_rdi.c`,
//! `arch_reg_code_from_rdi` (`arch/arch.c`) and `arch_from_rdi_arch`
//! (`rdi/rdi_local.c`), commit d33d0a49 of EpicGames/raddebugger; MIT,
//! Copyright (c) Epic Games Tools.

const std = @import("std");
const arch = @import("__root__.zig");
const rdi_format = @import("../rdi/format.zig");
const rdi_regs = @import("../rdi/regs.zig");

const Arch = arch.Arch;
const RegCode = arch.RegCode;
const RdiRegCodeX64 = rdi_regs.RegCodeX64;

/// `arch_from_rdi_arch`.
pub fn fromRdiArch(a: rdi_format.Arch) Arch {
    return switch (a) {
        .x86 => .x86,
        .x64 => .x64,
        else => .null,
    };
}

/// `rdi_reg_code_from_x64_table`: the RDI code of each x64 register code,
/// `nil` for the registers RDI has no code for. From the reference's
/// generated `rdi/x64/generated/rdi_x64.meta.c`: its first 95 entries,
/// the rest zero, as there.
pub const rdi_reg_code_from_x64: [arch.x64.reg_code_count]RdiRegCodeX64 = blk: {
    var t: [arch.x64.reg_code_count]RdiRegCodeX64 = @splat(.nil);
    const listed = [_]RdiRegCodeX64{
        .nil,   .rax,    .rcx,    .rdx,   .rbx,    .rsp,    .rbp,        .rsi,
        .rdi,   .r8,     .r9,     .r10,   .r11,    .r12,    .r13,        .r14,
        .r15,   .fsbase, .gsbase, .rip,   .rflags, .dr0,    .dr1,        .dr2,
        .dr3,   .dr4,    .dr5,    .dr6,   .dr7,    .st0,    .st1,        .st2,
        .st3,   .st4,    .st5,    .st6,   .st7,    .fcw,    .fsw,        .ftw,
        .fop,   .fcs,    .fds,    .fip,   .fdp,    .mxcsr,  .mxcsr_mask, .ss,
        .cs,    .ds,     .es,     .fs,    .gs,     .zmm0,   .zmm1,       .zmm2,
        .zmm3,  .zmm4,   .zmm5,   .zmm6,  .zmm7,   .zmm8,   .zmm9,       .zmm10,
        .zmm11, .zmm12,  .zmm13,  .zmm14, .zmm15,  .zmm16,  .zmm17,      .zmm18,
        .zmm19, .zmm20,  .zmm21,  .zmm22, .zmm23,  .zmm24,  .zmm25,      .zmm26,
        .zmm27, .zmm28,  .zmm29,  .zmm30, .zmm31,  .k0,     .k1,         .k2,
        .k3,    .k4,     .k5,     .k6,    .k7,     .cetmsr, .cetssp,
    };
    @memcpy(t[0..listed.len], &listed);
    break :blk t;
};

/// x86's, whose files here have x64's codes: a general register's is that
/// of the x64 one it is half of.
const rdi_reg_code_from_x86: [arch.x64.reg_code_count]RdiRegCodeX64 = blk: {
    @setEvalBranchQuota(10_000);
    var t: [arch.x64.reg_code_count]RdiRegCodeX64 = @splat(.nil);
    for (rdi_reg_code_from_x64, 0..) |rdi_code, i| {
        const code = @backingInt(arch.x86.fromX64(@fromBackingInt(i)));
        if (rdi_code != .nil and arch.x86.info.names[code].len != 0) t[code] = rdi_code;
    }
    break :blk t;
};

/// `arch_rdi_from_reg_code_table_from_arch`: the RDI code of each of
/// `a`'s register codes; one `nil` for an architecture with no table.
pub fn rdiFromRegCodeTable(a: Arch) []const u8 {
    return switch (a) {
        .x64 => std.mem.sliceAsBytes(&rdi_reg_code_from_x64),
        .x86 => std.mem.sliceAsBytes(&rdi_reg_code_from_x86),
        .null, .arm64, .arm32 => &.{0},
    };
}

/// `arch_reg_code_from_rdi`: the register code of `a` whose RDI code is
/// `code`; 0 where there is none.
pub fn regCodeFromRdi(a: Arch, code: u8) RegCode {
    const table = rdiFromRegCodeTable(a);
    const n = @min(table.len, arch.infoFromArch(a).regCodeCount());
    for (table[0..n], 0..) |rdi_code, c| {
        if (rdi_code == code) return @intCast(c);
    }
    return 0;
}
