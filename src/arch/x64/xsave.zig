//! The FXSAVE and XSAVE areas, their components and where the processor puts
//! them. A port of the RAD Debugger's `src/x64/x64.h` and `x64.c` (the
//! fxsave/xsave and cpuid parts), commit d33d0a49 of EpicGames/raddebugger;
//! MIT, Copyright (c) Epic Games Tools. On other hosts the cpuid queries
//! answer as the reference does there: no XSAVE, sizes and offsets 0.

const sysinfo = @import("builtin");

/// `X64_FXSave`, 512 bytes.
pub const FXSave = extern struct {
    fcw: u16 align(16),
    fsw: u16,
    ftw: u8,
    reserved1: u8,
    fop: u16,
    fip: u64,
    fdp: u64,
    mxcsr: u32,
    mxcsr_mask: u32,
    st_space: [8][16]u8,
    xmm_space: [16][16]u8,
    padding: [96]u8,
};

/// `X64_XSaveHeader`.
pub const XSaveHeader = extern struct {
    xstate_bv: u64,
    xcomp_bv: u64,
    reserved: [48]u8,
};

/// `X64_XSave`: the legacy area and the header; the extended area follows.
pub const XSave = extern struct {
    fxsave: FXSave align(64),
    header: XSaveHeader,
};

comptime {
    if (@sizeOf(FXSave) != 512 or @sizeOf(XSaveHeader) != 64 or @sizeOf(XSave) != 576) @compileError("xsave layout");
}

/// `X64_XStateComponentIdx`; a component's flag is `1 << index`.
pub const XStateComponent = enum(u5) {
    fp = 0,
    sse = 1,
    avx = 2,
    bndregs = 3,
    bndcsr = 4,
    opmask = 5,
    zmm_h = 6,
    zmm = 7,
    pt = 8,
    pkru = 9,
    pasid = 10,
    cetu = 11,
    cets = 12,
    hdc = 13,
    uintr = 14,
    lbr = 15,
    hwp = 16,
    tilecfg = 17,
    tiledata = 18,

    pub fn flag(c: XStateComponent) u64 {
        return @as(u64, 1) << @backingInt(c);
    }
};

/// Where each component sits in an XSAVE area; `X64_XSaveLayout`.
pub const XSaveLayout = struct {
    x87_offset: u64 = 0,
    sse_offset: u64 = 0,
    avx_offset: u64 = 0,
    bndregs_offset: u64 = 0,
    bndcfg_offset: u64 = 0,
    opmask_offset: u64 = 0,
    zmm_h_offset: u64 = 0,
    zmm_offset: u64 = 0,
    pt_offset: u64 = 0,
    pkru_offset: u64 = 0,
    pasid_offset: u64 = 0,
    cet_u_offset: u64 = 0,
    cet_s_offset: u64 = 0,
    hdc_offset: u64 = 0,
    uintr_offset: u64 = 0,
    lbr_offset: u64 = 0,
    hwp_offset: u64 = 0,
    tile_cfg_offset: u64 = 0,
    tile_data_offset: u64 = 0,
};

pub const Cpuid = struct { eax: u32 = 0, ebx: u32 = 0, ecx: u32 = 0, edx: u32 = 0 };

fn rawCpuid(leaf: u32, sub_leaf: u32) Cpuid {
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [_] "={eax}" (eax),
          [_] "={ebx}" (ebx),
          [_] "={ecx}" (ecx),
          [_] "={edx}" (edx),
        : [_] "{eax}" (leaf),
          [_] "{ecx}" (sub_leaf),
    );
    return .{ .eax = eax, .ebx = ebx, .ecx = ecx, .edx = edx };
}

/// The processor's answer to `cpuid` for `leaf` and `sub_leaf`, zeros past
/// its highest leaf or off x64; `x64_cpuid_ex` (`__get_cpuid_count`).
pub fn cpuidEx(leaf: u32, sub_leaf: u32) Cpuid {
    if (sysinfo.target.cpu.arch != .x86_64) return .{};
    const max = rawCpuid(leaf & 0x80000000, 0).eax;
    if (max == 0 or max < leaf) return .{};
    return rawCpuid(leaf, sub_leaf);
}

/// `x64_cpuid`.
pub fn cpuid(leaf: u32) Cpuid {
    return cpuidEx(leaf, 0);
}

/// `x64_is_xsave_supported`.
pub fn isXSaveSupported() bool {
    return cpuid(1).ecx & (1 << 26) != 0;
}

/// The size of the XSAVE area for the enabled components;
/// `x64_get_xsave_size`.
pub fn xsaveSize() u32 {
    return cpuidEx(0xd, 0).ebx;
}

/// FXSAVE's abridged tag word (a bit per register that is not empty) from
/// the full one (two bits per register, 3 for empty);
/// `x64_xsave_tag_word_from_real_tag_word`.
pub fn xsaveTagWordFromRealTagWord(ftw: u16) u16 {
    var compact: u16 = 0;
    for (0..8) |fpr| {
        const tag = (ftw >> @intCast(fpr * 2)) & 3;
        if (tag != 3) compact |= @as(u16, 1) << @intCast(fpr);
    }
    return compact;
}

/// Where component `c` sits in the XSAVE area, 0 when `xcr0` does not
/// enable it; `x64_xsave_offset_from_feature_flag`.
pub fn xsaveOffset(xcr0: u64, c: XStateComponent) u32 {
    if (sysinfo.target.cpu.arch != .x86_64) return 0;
    if (xcr0 & c.flag() == 0) return 0;
    return switch (c) {
        .fp => 0,
        .sse => 160,
        else => cpuidEx(0xd, @backingInt(c)).ebx,
    };
}

/// `x64_get_xsave_layout`.
pub fn xsaveLayout(xcr0: u64) XSaveLayout {
    return .{
        .x87_offset = xsaveOffset(xcr0, .fp),
        .sse_offset = xsaveOffset(xcr0, .sse),
        .avx_offset = xsaveOffset(xcr0, .avx),
        .bndregs_offset = xsaveOffset(xcr0, .bndregs),
        .bndcfg_offset = xsaveOffset(xcr0, .bndcsr),
        .opmask_offset = xsaveOffset(xcr0, .opmask),
        .zmm_h_offset = xsaveOffset(xcr0, .zmm_h),
        .zmm_offset = xsaveOffset(xcr0, .zmm),
        .pt_offset = xsaveOffset(xcr0, .pt),
        .pkru_offset = xsaveOffset(xcr0, .pkru),
        .pasid_offset = xsaveOffset(xcr0, .pasid),
        .cet_u_offset = xsaveOffset(xcr0, .cetu),
        .cet_s_offset = xsaveOffset(xcr0, .cets),
        .hdc_offset = xsaveOffset(xcr0, .hdc),
        .uintr_offset = xsaveOffset(xcr0, .uintr),
        .lbr_offset = xsaveOffset(xcr0, .lbr),
        .hwp_offset = xsaveOffset(xcr0, .hwp),
        .tile_cfg_offset = xsaveOffset(xcr0, .tilecfg),
        .tile_data_offset = xsaveOffset(xcr0, .tiledata),
    };
}
