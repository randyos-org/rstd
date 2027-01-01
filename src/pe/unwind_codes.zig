//! x64 unwind information: the `UNWIND_INFO` header an `.pdata` entry
//! points to, its unwind codes and their operations. Ported from the RAD
//! Debugger's `pe/pe.h` (`PE_UnwindInfo`, `PE_UnwindCode`,
//! `PE_UnwindOpCode`, `PE_UnwindGprRegX64`, `PE_UnwindInfoFlag_*` and the
//! `PE_UNWIND_*` macros) and `pe/pe.c` (`pe_slot_count_from_unwind_op_code`)
//! at d33d0a49 (MIT; Epic Games Tools).

/// `PE_UnwindInfo`; its codes follow it.
pub const UnwindInfo = extern struct {
    header: u8 = 0,
    prolog_size: u8 = 0,
    codes_num: u8 = 0,
    frame: u8 = 0,

    /// `PE_UNWIND_INFO_VERSION_FROM_HDR`.
    pub fn version(u: UnwindInfo) u8 {
        return u.header & 0x7;
    }

    /// `PE_UNWIND_INFO_FLAGS_FROM_HDR`: `UnwindInfoFlag`s.
    pub fn flags(u: UnwindInfo) u8 {
        return (u.header >> 3) & 0x1f;
    }

    /// The frame register's `GprReg`, 0 for none; `PE_UNWIND_INFO_REG_FROM_FRAME`.
    pub fn frameReg(u: UnwindInfo) u4 {
        return @truncate(u.frame);
    }

    /// The frame register's offset in 16-byte units; `PE_UNWIND_INFO_OFF_FROM_FRAME`.
    pub fn frameOff(u: UnwindInfo) u4 {
        return @truncate(u.frame >> 4);
    }
};

/// `PE_UnwindInfoFlag_*`.
pub const UnwindInfoFlag = struct {
    pub const ehandler: u8 = 1 << 0;
    pub const uhandler: u8 = 1 << 1;
    pub const fhandler: u8 = 3;
    pub const chained: u8 = 1 << 2;
};

/// A slot of the codes: an operation, or the operand of the one before;
/// `PE_UnwindCode`.
pub const UnwindCode = extern struct {
    off_in_prolog: u8 = 0,
    flags: u8 = 0,

    /// The slot read as an operand.
    pub fn int(c: UnwindCode) u16 {
        return @as(u16, c.off_in_prolog) | (@as(u16, c.flags) << 8);
    }

    /// `PE_UNWIND_OPCODE_FROM_FLAGS`.
    pub fn opCode(c: UnwindCode) u4 {
        return @truncate(c.flags);
    }

    /// `PE_UNWIND_INFO_FROM_FLAGS`.
    pub fn opInfo(c: UnwindCode) u4 {
        return @truncate(c.flags >> 4);
    }
};

/// `PE_UnwindOpCode`.
pub const OpCode = struct {
    pub const push_nonvol: u4 = 0;
    pub const alloc_large: u4 = 1;
    pub const alloc_small: u4 = 2;
    pub const set_fpreg: u4 = 3;
    pub const save_nonvol: u4 = 4;
    pub const save_nonvol_far: u4 = 5;
    pub const epilog: u4 = 6;
    pub const spare_code: u4 = 7;
    pub const save_xmm128: u4 = 8;
    pub const save_xmm128_far: u4 = 9;
    pub const push_machframe: u4 = 10;
};

/// The general registers as unwind codes number them; `PE_UnwindGprRegX64`.
pub const GprReg = enum(u4) { rax, rcx, rdx, rbx, rsp, rbp, rsi, rdi, r8, r9, r10, r11, r12, r13, r14, r15 };

/// How many slots an operation takes, 0 for an unknown one;
/// `pe_slot_count_from_unwind_op_code`.
pub fn slotCount(op: u4) u32 {
    return switch (op) {
        OpCode.push_nonvol, OpCode.alloc_small, OpCode.set_fpreg, OpCode.push_machframe => 1,
        OpCode.alloc_large, OpCode.save_nonvol, OpCode.epilog, OpCode.save_xmm128 => 2,
        OpCode.save_nonvol_far, OpCode.spare_code, OpCode.save_xmm128_far => 3,
        else => 0,
    };
}

/// The size of the codes as stored, rounded up to an even count;
/// `PE_UNWIND_INFO_GET_CODE_COUNT` in bytes.
pub fn codesSize(codes_num: u8) u64 {
    return ((@as(u64, codes_num) + 1) & ~@as(u64, 1)) * @sizeOf(UnwindCode);
}
