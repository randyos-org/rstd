//! An x64 register block's registers read and written by code, for the
//! PE unwinder; and the unwind codes' register numbers as codes
//! (`pe_x64_uwnd_reg_code_from_pe_gpr_reg`, `pe/x64/unwind/pe_x64_unwind.c`
//! of the RAD Debugger at d33d0a49; MIT, Copyright (c) Epic Games Tools).

const std = @import("std");
const arch = @import("../arch/__root__.zig");
const unwind_codes = @import("../pe/unwind_codes.zig");

const x64 = arch.x64;
const RegCode = x64.RegCode;

/// `pe_x64_uwnd_reg_code_from_pe_gpr_reg`.
pub fn codeFromGpr(gpr: unwind_codes.GprReg) RegCode {
    return switch (gpr) {
        .rax => .rax,
        .rcx => .rcx,
        .rdx => .rdx,
        .rbx => .rbx,
        .rsp => .rsp,
        .rbp => .rbp,
        .rsi => .rsi,
        .rdi => .rdi,
        .r8 => .r8,
        .r9 => .r9,
        .r10 => .r10,
        .r11 => .r11,
        .r12 => .r12,
        .r13 => .r13,
        .r14 => .r14,
        .r15 => .r15,
    };
}

/// The general register of an unwind code's or an instruction's number.
pub fn gprCode(n: u4) RegCode {
    return codeFromGpr(@fromBackingInt(n));
}

/// A register's value, its first eight bytes at most.
pub fn get(block: []const u8, code: RegCode) u64 {
    var buf: [8]u8 = @splat(0);
    _ = arch.readRange(arch.infoFromArch(.x64), block, x64.reg_ranges[@backingInt(code)], &buf);
    return std.mem.readInt(u64, &buf, .little);
}

/// Sets a register, as many of `v`'s low bytes as it holds.
pub fn set(block: []u8, code: RegCode, v: u64) void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, v, .little);
    _ = arch.writeRange(arch.infoFromArch(.x64), block, x64.reg_ranges[@backingInt(code)], &buf);
}

/// Sets a register's bytes from `src`.
pub fn setBytes(block: []u8, code: RegCode, src: []const u8) void {
    _ = arch.writeRange(arch.infoFromArch(.x64), block, x64.reg_ranges[@backingInt(code)], src);
}

/// `rsp + delta`, wrapping as the reference's unsigned arithmetic does.
pub fn addSigned(v: u64, delta: i64) u64 {
    return v +% @as(u64, @bitCast(delta));
}
