//! x64: the register block a debugger keeps, its registers' codes, names
//! and ranges, RFLAGS, the debug registers, the XSAVE area and the
//! exception vectors. A port of the RAD Debugger's `src/x64` (`x64.h`,
//! `x64.c`, `x64.mdesk`, `x64_exceptions.h`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const regs = @import("regs.zig");
const xsave = @import("xsave.zig");
const flags = @import("flags.zig");

pub const exceptions = @import("exceptions.zig");
pub const wincontext = @import("wincontext.zig");

pub const U80 = regs.U80;
pub const U512 = regs.U512;
pub const RegCode = regs.RegCode;
pub const RegBlock = regs.RegBlock;
pub const Reg = regs.Reg;
pub const reg_code_count = regs.reg_code_count;
pub const reg_table = regs.reg_table;
pub const reg_ranges = regs.reg_ranges;
pub const reg_names = regs.reg_names;
pub const reg_bases = regs.reg_bases;
pub const reg_is_vector = regs.reg_is_vector;

pub const RFlag = flags.RFlag;
pub const DebugStatus = flags.DebugStatus;
pub const DebugControl = flags.DebugControl;
pub const BreakpointType = flags.BreakpointType;
pub const DebugBreakType = flags.DebugBreakType;
pub const DebugBreakError = flags.DebugBreakError;
pub const setDebugBreak = flags.setDebugBreak;

pub const FXSave = xsave.FXSave;
pub const XSaveHeader = xsave.XSaveHeader;
pub const XSave = xsave.XSave;
pub const XStateComponent = xsave.XStateComponent;
pub const XSaveLayout = xsave.XSaveLayout;
pub const Cpuid = xsave.Cpuid;
pub const cpuid = xsave.cpuid;
pub const cpuidEx = xsave.cpuidEx;
pub const isXSaveSupported = xsave.isXSaveSupported;
pub const xsaveSize = xsave.xsaveSize;
pub const xsaveTagWordFromRealTagWord = xsave.xsaveTagWordFromRealTagWord;
pub const xsaveOffset = xsave.xsaveOffset;
pub const xsaveLayout = xsave.xsaveLayout;

test {
    _ = @import("_test/x64.zig");
}
