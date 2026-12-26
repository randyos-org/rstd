//! CodeView's and COFF's enumerations as RDI's. Ported from the RAD
//! Debugger's `rdi_from_codeview/rdi_from_codeview.c` ("CodeView => RDI
//! Canonical Conversions") and `rdi_from_coff/rdi_from_coff.c`
//! (`c2r_rdi_binary_section_flags_from_coff_section_flags`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../codeview/__root__.zig");
const format = @import("../../format.zig");
const types = @import("../../types.zig");
const regs = @import("../../regs.zig");

/// `cv2r_rdi_arch_from_cv_arch`: x64, and x86, which the reference does not
/// convert.
pub fn archFromCvArch(arch: codeview.Arch) format.Arch {
    return switch (arch) {
        .x64 => .x64,
        .@"8086", .@"80286", .@"80386", .@"80486", .pentium, .pentiumii, .pentiumiii => .x86,
        else => .null,
    };
}

/// `CV_REG_XMM7`, and x86's `CV_REG_YMM0`.
const last_shared_reg = 161;
const x86_ymm0 = 252;

/// `cv2r_rdi_reg_code_from_cv_reg_code`: the full register that holds
/// CodeView register `reg`, as `CV_Reg_X64_XList` names it; 0 for an
/// unknown register or another architecture. x86's are x64's halves, with
/// the same numbers up to the last xmm register's.
pub fn regCodeFromCvReg(arch: format.Arch, reg: codeview.kinds.Reg) u8 {
    if (arch == .x86 and reg > last_shared_reg) return if (reg >= x86_ymm0 and reg < x86_ymm0 + 8) @backingInt(regs.RegCodeX64.zmm0) + @as(u8, @intCast(reg - x86_ymm0)) else 0;
    if (arch != .x64 and arch != .x86) return 0;
    const info = codeview.x64RegInfo(reg) orelse return 0;
    const code = std.meta.stringToEnum(regs.RegCodeX64, info.base) orelse return 0;
    return @backingInt(code);
}

/// The bytes of a full register that a CodeView register names.
pub const Register = struct {
    /// RDI's of the full register.
    code: u8,
    pos: u8,
    size: u8,
};

/// Null for a register `regCodeFromCvReg` does not know.
pub fn registerFromCvReg(arch: format.Arch, reg: codeview.kinds.Reg) ?Register {
    const code = regCodeFromCvReg(arch, reg);
    if (code == 0) return null;
    if (arch == .x86 and reg > last_shared_reg) return .{ .code = code, .pos = 0, .size = 32 };
    const info = codeview.x64RegInfo(reg) orelse return null;
    return .{ .code = code, .pos = info.pos, .size = info.size };
}

/// `cv2r_rdi_language_from_cv_language`.
pub fn languageFromCvLanguage(language: codeview.kinds.Language) format.Language {
    return switch (language) {
        .c => .c,
        .cxx => .cplusplus,
        else => .null,
    };
}

/// `cv2r_rdi_type_kind_from_cv_basic_type`.
pub fn typeKindFromCvBasicType(basic_type: codeview.BasicType) types.TypeKind {
    return switch (basic_type) {
        .void => .void,
        .hresult => .hresult,
        .rchar, .char, .char8 => .char8,
        .uchar => .uchar8,
        .wchar => .uchar16,
        .char16 => .char16,
        .char32 => .char32,
        .bool8, .int8 => .s8,
        .bool16, .int16, .short => .s16,
        .bool32, .int32, .long => .s32,
        .bool64, .int64, .quad => .s64,
        .int128, .oct => .s128,
        .uint8 => .u8,
        .uint16, .ushort => .u16,
        .uint32, .ulong => .u32,
        .uint64, .uquad => .u64,
        .uint128, .uoct => .u128,
        .float16 => .f16,
        .float32 => .f32,
        .float32pp => .f32pp,
        .float48 => .f48,
        .float64 => .f64,
        .float80 => .f80,
        .float128 => .f128,
        .complex32 => .complex_f32,
        .complex64 => .complex_f64,
        .complex80 => .complex_f80,
        .complex128 => .complex_f128,
        .ptr => .handle,
        else => .null,
    };
}

/// `cv2r_rdi_from_cv_c13_checksum_kind`.
pub fn checksumKindFromCv(k: codeview.c13.ChecksumKind) format.ChecksumKind {
    return switch (k) {
        .md5 => .md5,
        .sha1 => .sha1,
        .sha256 => .sha256,
        else => .null,
    };
}

/// `c2r_rdi_binary_section_flags_from_coff_section_flags`.
pub fn binarySectionFlagsFromCoff(flags: std.coff.SectionHeader.Flags) u32 {
    var result: u32 = 0;
    if (flags.MEM_READ) result |= format.BinarySectionFlags.read;
    if (flags.MEM_WRITE) result |= format.BinarySectionFlags.write;
    if (flags.MEM_EXECUTE) result |= format.BinarySectionFlags.execute;
    return result;
}

test "rdi frompdb: canonical conversions" {
    try std.testing.expectEqual(format.Arch.x64, archFromCvArch(.x64));
    try std.testing.expectEqual(format.Arch.x86, archFromCvArch(.pentiumiii));
    try std.testing.expectEqual(format.Arch.null, archFromCvArch(.arm64));
    try std.testing.expectEqual(format.Language.cplusplus, languageFromCvLanguage(.cxx));
    try std.testing.expectEqual(types.TypeKind.s32, typeKindFromCvBasicType(.bool32));
    try std.testing.expectEqual(types.TypeKind.handle, typeKindFromCvBasicType(.ptr));
    try std.testing.expectEqual(format.ChecksumKind.sha256, checksumKindFromCv(.sha256));
    try std.testing.expectEqual(@backingInt(regs.RegCodeX64.rax), regCodeFromCvReg(.x64, @backingInt(codeview.X64Reg.eax)));
    try std.testing.expectEqual(@backingInt(regs.RegCodeX64.rsp), regCodeFromCvReg(.x64, @backingInt(codeview.X64Reg.rsp)));
    try std.testing.expectEqual(@as(u8, 0), regCodeFromCvReg(.x86, @backingInt(codeview.X64Reg.rsp)));
    try std.testing.expectEqual(@backingInt(regs.RegCodeX64.rbp), regCodeFromCvReg(.x86, @backingInt(codeview.X64Reg.ebp)));
    try std.testing.expectEqual(@backingInt(regs.RegCodeX64.zmm7), regCodeFromCvReg(.x86, x86_ymm0 + 7));
    try std.testing.expectEqual(Register{ .code = @backingInt(regs.RegCodeX64.zmm7), .pos = 0, .size = 32 }, registerFromCvReg(.x86, x86_ymm0 + 7));
    try std.testing.expectEqual(Register{ .code = @backingInt(regs.RegCodeX64.rax), .pos = 1, .size = 1 }, registerFromCvReg(.x64, @backingInt(codeview.X64Reg.ah)));
    try std.testing.expectEqual(null, registerFromCvReg(.x86, @backingInt(codeview.X64Reg.rsp)));
}
