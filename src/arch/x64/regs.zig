//! The x64 register block and its registers' codes, names and byte ranges:
//! the table `X64_RegTable` of the RAD Debugger's `src/x64/x64.mdesk` (and
//! what its generator makes of it, `x64/generated/x64.meta.h`), commit
//! d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.
//! Kept by hand from that table; its RDI and DWARF columns belong to those
//! formats and are left out.

const std = @import("std");

/// An 80-bit x87 value; `U80`.
pub const U80 = extern struct {
    int1_frac63: u64 align(1),
    sign1_exp15: u16 align(1),
};

/// A 512-bit vector register; `U512`.
pub const U512 = extern union {
    u8: [64]u8,
    u16: [32]u16,
    u32: [16]u32,
    u64: [8]u64,
    f32: [16]f32,
    f64: [8]f64,
};

/// Every register: the base registers, then the aliases of their parts.
pub const RegCode = enum(u8) {
    nil,
    rax,
    rcx,
    rdx,
    rbx,
    rsp,
    rbp,
    rsi,
    rdi,
    r8,
    r9,
    r10,
    r11,
    r12,
    r13,
    r14,
    r15,
    fsbase,
    gsbase,
    rip,
    rflags,
    dr0,
    dr1,
    dr2,
    dr3,
    dr4,
    dr5,
    dr6,
    dr7,
    st0,
    st1,
    st2,
    st3,
    st4,
    st5,
    st6,
    st7,
    fcw,
    fsw,
    ftw,
    fop,
    fcs,
    fds,
    fip,
    fdp,
    mxcsr,
    mxcsr_mask,
    ss,
    cs,
    ds,
    es,
    fs,
    gs,
    zmm0,
    zmm1,
    zmm2,
    zmm3,
    zmm4,
    zmm5,
    zmm6,
    zmm7,
    zmm8,
    zmm9,
    zmm10,
    zmm11,
    zmm12,
    zmm13,
    zmm14,
    zmm15,
    zmm16,
    zmm17,
    zmm18,
    zmm19,
    zmm20,
    zmm21,
    zmm22,
    zmm23,
    zmm24,
    zmm25,
    zmm26,
    zmm27,
    zmm28,
    zmm29,
    zmm30,
    zmm31,
    k0,
    k1,
    k2,
    k3,
    k4,
    k5,
    k6,
    k7,
    cetmsr,
    cetssp,
    eax,
    ecx,
    edx,
    ebx,
    esp,
    ebp,
    esi,
    edi,
    r8d,
    r9d,
    r10d,
    r11d,
    r12d,
    r13d,
    r14d,
    r15d,
    eflags,
    ax,
    cx,
    dx,
    bx,
    si,
    di,
    sp,
    bp,
    ip,
    r8w,
    r9w,
    r10w,
    r11w,
    r12w,
    r13w,
    r14w,
    r15w,
    al,
    cl,
    dl,
    bl,
    sil,
    dil,
    bpl,
    spl,
    r8b,
    r9b,
    r10b,
    r11b,
    r12b,
    r13b,
    r14b,
    r15b,
    ah,
    ch,
    dh,
    bh,
    xmm0,
    xmm1,
    xmm2,
    xmm3,
    xmm4,
    xmm5,
    xmm6,
    xmm7,
    xmm8,
    xmm9,
    xmm10,
    xmm11,
    xmm12,
    xmm13,
    xmm14,
    xmm15,
    ymm0,
    ymm1,
    ymm2,
    ymm3,
    ymm4,
    ymm5,
    ymm6,
    ymm7,
    ymm8,
    ymm9,
    ymm10,
    ymm11,
    ymm12,
    ymm13,
    ymm14,
    ymm15,
    mm0,
    mm1,
    mm2,
    mm3,
    mm4,
    mm5,
    mm6,
    mm7,
};

pub const reg_code_count = @typeInfo(RegCode).@"enum".field_names.len;

/// The registers' values as the debugger keeps them; `X64_RegBlock`.
pub const RegBlock = extern struct {
    rax: u64 = 0,
    rcx: u64 = 0,
    rdx: u64 = 0,
    rbx: u64 = 0,
    rsp: u64 = 0,
    rbp: u64 = 0,
    rsi: u64 = 0,
    rdi: u64 = 0,
    r8: u64 = 0,
    r9: u64 = 0,
    r10: u64 = 0,
    r11: u64 = 0,
    r12: u64 = 0,
    r13: u64 = 0,
    r14: u64 = 0,
    r15: u64 = 0,
    fsbase: u64 = 0,
    gsbase: u64 = 0,
    rip: u64 = 0,
    rflags: u64 = 0,
    dr0: u64 = 0,
    dr1: u64 = 0,
    dr2: u64 = 0,
    dr3: u64 = 0,
    dr4: u64 = 0,
    dr5: u64 = 0,
    dr6: u64 = 0,
    dr7: u64 = 0,
    st: [8]U80 = @splat(.{ .int1_frac63 = 0, .sign1_exp15 = 0 }),
    fcw: u16 = 0,
    fsw: u16 = 0,
    ftw: u8 = 0,
    fop: u16 = 0,
    fcs: u16 = 0,
    fds: u16 = 0,
    fip: u64 = 0,
    fdp: u64 = 0,
    mxcsr: u32 = 0,
    mxcsr_mask: u32 = 0,
    ss: u16 = 0,
    cs: u16 = 0,
    ds: u16 = 0,
    es: u16 = 0,
    fs: u16 = 0,
    gs: u16 = 0,
    zmm: [32]U512 = @splat(.{ .u64 = @splat(0) }),
    k: [8]u64 = @splat(0),
    cetmsr: u64 = 0,
    cetssp: u64 = 0,

    pub fn bytes(block: *RegBlock) []u8 {
        return std.mem.asBytes(block);
    }

    pub fn constBytes(block: *const RegBlock) []const u8 {
        return std.mem.asBytes(block);
    }
};

/// A row of `X64_RegTable`: the register an alias is part of (`.nil` for a
/// base register), the alias's offset in it, its size, and whether it is a
/// vector register.
pub const Reg = struct {
    base: RegCode,
    off: u8,
    size: u8,
    vector: bool,
};

/// `X64_RegTable`, one row per `RegCode`.
pub const reg_table = [reg_code_count]Reg{
    .{ .base = .nil, .off = 0, .size = 0, .vector = false }, // nil
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rax
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rcx
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rdx
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rbx
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rsp
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rbp
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rsi
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rdi
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r8
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r9
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r10
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r11
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r12
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r13
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r14
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // r15
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // fsbase
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // gsbase
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rip
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // rflags
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr0
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr1
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr2
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr3
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr4
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr5
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr6
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // dr7
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st0
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st1
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st2
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st3
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st4
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st5
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st6
    .{ .base = .nil, .off = 0, .size = 10, .vector = false }, // st7
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // fcw
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // fsw
    .{ .base = .nil, .off = 0, .size = 1, .vector = false }, // ftw
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // fop
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // fcs
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // fds
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // fip
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // fdp
    .{ .base = .nil, .off = 0, .size = 4, .vector = false }, // mxcsr
    .{ .base = .nil, .off = 0, .size = 4, .vector = false }, // mxcsr_mask
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // ss
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // cs
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // ds
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // es
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // fs
    .{ .base = .nil, .off = 0, .size = 2, .vector = false }, // gs
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm0
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm1
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm2
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm3
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm4
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm5
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm6
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm7
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm8
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm9
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm10
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm11
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm12
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm13
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm14
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm15
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm16
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm17
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm18
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm19
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm20
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm21
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm22
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm23
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm24
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm25
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm26
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm27
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm28
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm29
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm30
    .{ .base = .nil, .off = 0, .size = 64, .vector = true }, // zmm31
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k0
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k1
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k2
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k3
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k4
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k5
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k6
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // k7
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // cetmsr
    .{ .base = .nil, .off = 0, .size = 8, .vector = false }, // cetssp
    .{ .base = .rax, .off = 0, .size = 4, .vector = false }, // eax
    .{ .base = .rcx, .off = 0, .size = 4, .vector = false }, // ecx
    .{ .base = .rdx, .off = 0, .size = 4, .vector = false }, // edx
    .{ .base = .rbx, .off = 0, .size = 4, .vector = false }, // ebx
    .{ .base = .rsp, .off = 0, .size = 4, .vector = false }, // esp
    .{ .base = .rbp, .off = 0, .size = 4, .vector = false }, // ebp
    .{ .base = .rsi, .off = 0, .size = 4, .vector = false }, // esi
    .{ .base = .rdi, .off = 0, .size = 4, .vector = false }, // edi
    .{ .base = .r8, .off = 0, .size = 4, .vector = false }, // r8d
    .{ .base = .r9, .off = 0, .size = 4, .vector = false }, // r9d
    .{ .base = .r10, .off = 0, .size = 4, .vector = false }, // r10d
    .{ .base = .r11, .off = 0, .size = 4, .vector = false }, // r11d
    .{ .base = .r12, .off = 0, .size = 4, .vector = false }, // r12d
    .{ .base = .r13, .off = 0, .size = 4, .vector = false }, // r13d
    .{ .base = .r14, .off = 0, .size = 4, .vector = false }, // r14d
    .{ .base = .r15, .off = 0, .size = 4, .vector = false }, // r15d
    .{ .base = .rflags, .off = 0, .size = 4, .vector = false }, // eflags
    .{ .base = .rax, .off = 0, .size = 2, .vector = false }, // ax
    .{ .base = .rcx, .off = 0, .size = 2, .vector = false }, // cx
    .{ .base = .rdx, .off = 0, .size = 2, .vector = false }, // dx
    .{ .base = .rbx, .off = 0, .size = 2, .vector = false }, // bx
    .{ .base = .rsi, .off = 0, .size = 2, .vector = false }, // si
    .{ .base = .rdi, .off = 0, .size = 2, .vector = false }, // di
    .{ .base = .rsp, .off = 0, .size = 2, .vector = false }, // sp
    .{ .base = .rbp, .off = 0, .size = 2, .vector = false }, // bp
    .{ .base = .rip, .off = 0, .size = 2, .vector = false }, // ip
    .{ .base = .r8, .off = 0, .size = 2, .vector = false }, // r8w
    .{ .base = .r9, .off = 0, .size = 2, .vector = false }, // r9w
    .{ .base = .r10, .off = 0, .size = 2, .vector = false }, // r10w
    .{ .base = .r11, .off = 0, .size = 2, .vector = false }, // r11w
    .{ .base = .r12, .off = 0, .size = 2, .vector = false }, // r12w
    .{ .base = .r13, .off = 0, .size = 2, .vector = false }, // r13w
    .{ .base = .r14, .off = 0, .size = 2, .vector = false }, // r14w
    .{ .base = .r15, .off = 0, .size = 2, .vector = false }, // r15w
    .{ .base = .rax, .off = 0, .size = 1, .vector = false }, // al
    .{ .base = .rcx, .off = 0, .size = 1, .vector = false }, // cl
    .{ .base = .rdx, .off = 0, .size = 1, .vector = false }, // dl
    .{ .base = .rbx, .off = 0, .size = 1, .vector = false }, // bl
    .{ .base = .rsi, .off = 0, .size = 1, .vector = false }, // sil
    .{ .base = .rdi, .off = 0, .size = 1, .vector = false }, // dil
    .{ .base = .rbp, .off = 0, .size = 1, .vector = false }, // bpl
    .{ .base = .rsp, .off = 0, .size = 1, .vector = false }, // spl
    .{ .base = .r8, .off = 0, .size = 1, .vector = false }, // r8b
    .{ .base = .r9, .off = 0, .size = 1, .vector = false }, // r9b
    .{ .base = .r10, .off = 0, .size = 1, .vector = false }, // r10b
    .{ .base = .r11, .off = 0, .size = 1, .vector = false }, // r11b
    .{ .base = .r12, .off = 0, .size = 1, .vector = false }, // r12b
    .{ .base = .r13, .off = 0, .size = 1, .vector = false }, // r13b
    .{ .base = .r14, .off = 0, .size = 1, .vector = false }, // r14b
    .{ .base = .r15, .off = 0, .size = 1, .vector = false }, // r15b
    .{ .base = .rax, .off = 1, .size = 1, .vector = false }, // ah
    .{ .base = .rcx, .off = 1, .size = 1, .vector = false }, // ch
    .{ .base = .rdx, .off = 1, .size = 1, .vector = false }, // dh
    .{ .base = .rbx, .off = 1, .size = 1, .vector = false }, // bh
    .{ .base = .zmm0, .off = 0, .size = 16, .vector = true }, // xmm0
    .{ .base = .zmm1, .off = 0, .size = 16, .vector = true }, // xmm1
    .{ .base = .zmm2, .off = 0, .size = 16, .vector = true }, // xmm2
    .{ .base = .zmm3, .off = 0, .size = 16, .vector = true }, // xmm3
    .{ .base = .zmm4, .off = 0, .size = 16, .vector = true }, // xmm4
    .{ .base = .zmm5, .off = 0, .size = 16, .vector = true }, // xmm5
    .{ .base = .zmm6, .off = 0, .size = 16, .vector = true }, // xmm6
    .{ .base = .zmm7, .off = 0, .size = 16, .vector = true }, // xmm7
    .{ .base = .zmm8, .off = 0, .size = 16, .vector = true }, // xmm8
    .{ .base = .zmm9, .off = 0, .size = 16, .vector = true }, // xmm9
    .{ .base = .zmm10, .off = 0, .size = 16, .vector = true }, // xmm10
    .{ .base = .zmm11, .off = 0, .size = 16, .vector = true }, // xmm11
    .{ .base = .zmm12, .off = 0, .size = 16, .vector = true }, // xmm12
    .{ .base = .zmm13, .off = 0, .size = 16, .vector = true }, // xmm13
    .{ .base = .zmm14, .off = 0, .size = 16, .vector = true }, // xmm14
    .{ .base = .zmm15, .off = 0, .size = 16, .vector = true }, // xmm15
    .{ .base = .zmm0, .off = 0, .size = 32, .vector = true }, // ymm0
    .{ .base = .zmm1, .off = 0, .size = 32, .vector = true }, // ymm1
    .{ .base = .zmm2, .off = 0, .size = 32, .vector = true }, // ymm2
    .{ .base = .zmm3, .off = 0, .size = 32, .vector = true }, // ymm3
    .{ .base = .zmm4, .off = 0, .size = 32, .vector = true }, // ymm4
    .{ .base = .zmm5, .off = 0, .size = 32, .vector = true }, // ymm5
    .{ .base = .zmm6, .off = 0, .size = 32, .vector = true }, // ymm6
    .{ .base = .zmm7, .off = 0, .size = 32, .vector = true }, // ymm7
    .{ .base = .zmm8, .off = 0, .size = 32, .vector = true }, // ymm8
    .{ .base = .zmm9, .off = 0, .size = 32, .vector = true }, // ymm9
    .{ .base = .zmm10, .off = 0, .size = 32, .vector = true }, // ymm10
    .{ .base = .zmm11, .off = 0, .size = 32, .vector = true }, // ymm11
    .{ .base = .zmm12, .off = 0, .size = 32, .vector = true }, // ymm12
    .{ .base = .zmm13, .off = 0, .size = 32, .vector = true }, // ymm13
    .{ .base = .zmm14, .off = 0, .size = 32, .vector = true }, // ymm14
    .{ .base = .zmm15, .off = 0, .size = 32, .vector = true }, // ymm15
    .{ .base = .st0, .off = 0, .size = 8, .vector = true }, // mm0
    .{ .base = .st1, .off = 0, .size = 8, .vector = true }, // mm1
    .{ .base = .st2, .off = 0, .size = 8, .vector = true }, // mm2
    .{ .base = .st3, .off = 0, .size = 8, .vector = true }, // mm3
    .{ .base = .st4, .off = 0, .size = 8, .vector = true }, // mm4
    .{ .base = .st5, .off = 0, .size = 8, .vector = true }, // mm5
    .{ .base = .st6, .off = 0, .size = 8, .vector = true }, // mm6
    .{ .base = .st7, .off = 0, .size = 8, .vector = true }, // mm7
};

const Range = @import("../__root__.zig").Range;

/// A base register's offset in the block; the numbered ones are elements
/// of the block's arrays.
fn blockOffset(comptime name: []const u8) u16 {
    const arrays = [_]struct { prefix: []const u8, field: []const u8, size: u16 }{
        .{ .prefix = "st", .field = "st", .size = @sizeOf(U80) },
        .{ .prefix = "zmm", .field = "zmm", .size = @sizeOf(U512) },
        .{ .prefix = "k", .field = "k", .size = 8 },
    };
    inline for (arrays) |a| {
        if (name.len > a.prefix.len and std.mem.startsWith(u8, name, a.prefix) and std.ascii.isDigit(name[a.prefix.len])) {
            const n = std.fmt.parseInt(u16, name[a.prefix.len..], 10) catch unreachable;
            return @offsetOf(RegBlock, a.field) + n * a.size;
        }
    }
    return @offsetOf(RegBlock, name);
}

/// Per register code, its bytes in the block; `x64_reg_code_rng_table`.
pub const reg_ranges: [reg_code_count]Range = blk: {
    @setEvalBranchQuota(20000);
    var out: [reg_code_count]Range = undefined;
    out[0] = .{};
    for (1..reg_code_count) |i| {
        const row = reg_table[i];
        const name = if (row.base == .nil) @tagName(@as(RegCode, @fromBackingInt(i))) else @tagName(row.base);
        const min = blockOffset(name) + row.off;
        out[i] = .{ .min = min, .max = min + row.size };
    }
    break :blk out;
};

/// `x64_reg_code_name_table`.
pub const reg_names: [reg_code_count][]const u8 = blk: {
    var out: [reg_code_count][]const u8 = undefined;
    for (&out, 0..) |*n, i| n.* = @tagName(@as(RegCode, @fromBackingInt(i)));
    break :blk out;
};

/// `x64_reg_code_base_table`.
pub const reg_bases: [reg_code_count]u8 = blk: {
    var out: [reg_code_count]u8 = undefined;
    for (&out, reg_table) |*b, row| b.* = @backingInt(row.base);
    break :blk out;
};

/// `x64_reg_code_is_vector_table`.
pub const reg_is_vector: [reg_code_count]bool = blk: {
    var out: [reg_code_count]bool = undefined;
    for (&out, reg_table) |*v, row| v.* = row.vector;
    break :blk out;
};
