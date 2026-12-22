//! RFLAGS and the debug registers' status and control bits. A port of the
//! RAD Debugger's `src/x64/x64.h` and `x64.c` (`x64_set_debug_break`),
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools.

/// `X64_RFlags`.
pub const RFlag = struct {
    pub const carry: u64 = 1 << 0;
    pub const parity: u64 = 1 << 2;
    pub const aux_carry: u64 = 1 << 4;
    pub const zero: u64 = 1 << 6;
    pub const sign: u64 = 1 << 7;
    pub const trap: u64 = 1 << 8;
    pub const interrupt: u64 = 1 << 9;
    pub const direction: u64 = 1 << 10;
    pub const overflow: u64 = 1 << 11;
    pub const io_privilege: u64 = 3 << 12;
    pub const nt: u64 = 1 << 14;
    pub const md: u64 = 1 << 15;
    pub const rf: u64 = 1 << 16;
    pub const vm: u64 = 1 << 17;
    pub const ac: u64 = 1 << 18;
    pub const vif: u64 = 1 << 19;
    pub const vip: u64 = 1 << 20;
    pub const aes: u64 = 1 << 30;
    pub const ai: u64 = 1 << 31;
};

/// DR6; `X64_DebugStatusFlags`.
pub const DebugStatus = struct {
    pub const b0: u64 = 1 << 0;
    pub const b1: u64 = 1 << 1;
    pub const b2: u64 = 1 << 2;
    pub const b3: u64 = 1 << 3;
    pub const bus_lock: u64 = 1 << 11;
    pub const debug_register_access: u64 = 1 << 13;
    pub const single_step: u64 = 1 << 14;
    pub const task_switch: u64 = 1 << 15;
    pub const rtm: u64 = 1 << 16;
};

/// DR7; `X64_DebugControlFlags`, with the reference's names.
pub const DebugControl = struct {
    pub const l0: u64 = 1 << 0;
    pub const l1: u64 = 1 << 2;
    pub const l2: u64 = 1 << 4;
    pub const l3: u64 = 1 << 6;
    pub const g0: u64 = 1 << 1;
    pub const g1: u64 = 1 << 3;
    pub const g3: u64 = 1 << 5;
    pub const g4: u64 = 1 << 7;
    pub const le: u64 = 1 << 8;
    pub const ge: u64 = 1 << 9;
    pub const rtm: u64 = 1 << 11;
    pub const gd: u64 = 1 << 13;
    pub const rw0: u64 = 3 << 16;
    pub const rw1: u64 = 3 << 20;
    pub const rw2: u64 = 3 << 24;
    pub const fw3: u64 = 3 << 26;
    pub const len0: u64 = 3 << 18;
    pub const len1: u64 = 3 << 22;
    pub const len2: u64 = 3 << 26;
    pub const len3: u64 = 3 << 30;
};

/// `X64_BreakpointType`.
pub const BreakpointType = enum { null, local, global };

/// `X64_DebugBreakType`.
pub const DebugBreakType = enum { null, exec, write, read_write_io, read_write_no_fetch };

pub const DebugBreakError = error{ ExecuteWithSize, BadSize };

/// Sets hardware breakpoint `trap_idx` in the debug registers `drs` (DR0 to
/// DR7) at `addr`, for `size` bytes (0, 1, 2, 4 or 8; 0 for execution);
/// `x64_set_debug_break`.
pub fn setDebugBreak(drs: *[8]u64, trap_idx: u2, addr: u64, size: u64, bp_type: BreakpointType, break_type: DebugBreakType) DebugBreakError!void {
    if (break_type == .exec and size != 0) return error.ExecuteWithSize;
    const len_bits: u64 = switch (size) {
        0, 1 => 0b00,
        2 => 0b01,
        4 => 0b11,
        8 => 0b10,
        else => return error.BadSize,
    };
    const i: u6 = trap_idx;
    drs[i] = addr;
    const dr7 = &drs[7];
    dr7.* &= ~(@as(u64, 3) << (i * 2));
    switch (bp_type) {
        .null => {},
        .local => dr7.* |= @as(u64, 1) << (i * 2),
        .global => dr7.* |= @as(u64, 2) << (i * 2),
    }
    const rw_bits: u64 = switch (break_type) {
        .null, .exec => 0b00,
        .write => 0b01,
        .read_write_io => 0b10,
        .read_write_no_fetch => 0b11,
    };
    dr7.* &= ~(@as(u64, 0b1111) << (16 + i * 4));
    dr7.* |= (rw_bits | (len_bits << 2)) << (16 + i * 4);
}
