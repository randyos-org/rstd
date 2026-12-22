//! x64's exception vectors and page-fault error bits. A port of the RAD
//! Debugger's `src/x64/x64_exceptions.h`, commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

/// `X64_ExceptionCode`.
pub const ExceptionCode = enum(u8) {
    /// Divide error: division by zero or quotient overflow.
    de = 0,
    /// Debug exception (single stepping, hardware breakpoint).
    db = 1,
    nmi = 2,
    /// Breakpoint (int3).
    bp = 3,
    of = 4,
    /// Bound range exceeded.
    br = 5,
    /// Invalid opcode.
    ud = 6,
    /// Device not available.
    nm = 7,
    /// Double fault.
    df = 8,
    /// Coprocessor segment overrun (obsolete).
    @"9" = 9,
    /// Invalid task-state segment.
    ts = 10,
    /// Segment not present.
    np = 11,
    /// Stack-segment fault.
    ss = 12,
    /// General-protection fault.
    gp = 13,
    /// Page fault.
    pf = 14,
    /// Reserved; Linux names it X86_TRAP_SPURIOUS.
    @"15" = 15,
    /// x87 floating-point exception.
    mf = 16,
    /// Alignment check.
    ac = 17,
    /// Machine check.
    mc = 18,
    /// SIMD floating-point exception.
    xf = 19,
    /// Virtualization exception.
    ve = 20,
    /// Control-protection exception.
    cp = 21,
    /// Hypervisor injection exception.
    amd_hv = 28,
    /// VMM communication exception.
    amd_vc = 29,
    /// Security exception.
    amd_sx = 30,
    _,
};

/// `X64_PageFaultError`.
pub const PageFaultError = struct {
    pub const protection: u32 = 1 << 0;
    pub const write: u32 = 1 << 1;
    pub const user: u32 = 1 << 2;
    pub const reserved_bit: u32 = 1 << 3;
    pub const instruction_fetch: u32 = 1 << 4;
    pub const protection_key: u32 = 1 << 5;
    pub const shadow_stack: u32 = 1 << 6;
};
