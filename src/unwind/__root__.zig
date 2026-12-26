//! Unwinding a thread's stack one frame at a time: from a frame's
//! registers and the memory around them, the registers of its caller. A
//! port of the RAD Debugger's `src/unwind` (`unwind.h`, `unwind.c` and the
//! table of `unwind.mdesk`) and `src/pe/x64/unwind` (`pe_x64_unwind.h`,
//! `.c`), commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic
//! Games Tools. Memory comes from a `MemoryMap` filled by the caller: a
//! step that needs bytes it lacks says which, so that the caller reads
//! them and steps again. Plain data, no OS calls. ELF
//! images have an unwinder of RSTD's own (`elf_x64.zig`) in place of the
//! reference's, which reads `.eh_frame`.

const std = @import("std");
const arch_mod = @import("../arch/__root__.zig");
const bytes = @import("../bytes.zig");

pub const MemoryMap = @import("MemoryMap.zig");
pub const pe_x64 = @import("pe_x64.zig");
pub const pe_x86 = @import("pe_x86.zig");
pub const elf_x64 = @import("elf_x64.zig");
pub const x86_frames = @import("x86_frames.zig");
pub const entry = @import("entry/__root__.zig");

const Arch = arch_mod.Arch;
pub const Range = bytes.Range;

/// Which unwinder a module's frames take; `UWND_Unwinder`.
pub const Unwinder = enum(u8) {
    /// Takes the return address at the stack pointer.
    null,
    /// By the image's `.pdata` and unwind codes.
    pe_x64,
    /// By the frames the debug information tells and the chain of frame
    /// pointers, of 32-bit code.
    pe_x86,
    /// The same of x64 code in an ELF image.
    elf_x64,
};

/// `UWND_StepStatus`.
pub const StepStatus = enum { @"error", failed_memory_read, good };

/// `UWND_StepResult`.
pub const StepResult = struct {
    status: StepStatus = .@"error",
    /// The bytes a `failed_memory_read` step lacked.
    missed_read: Range = .{},

    pub fn missed(vaddr: u64, size: u64) StepResult {
        return .{ .status = .failed_memory_read, .missed_read = .{ .min = vaddr, .max = vaddr +| size } };
    }
};

/// Where a module is and its unwind tables; `UWND_ModuleInfo`, whose
/// unwind info is here the image's `.pdata` as it is in memory.
pub const ModuleInfo = struct {
    base_vaddr: u64 = 0,
    /// The `.pdata` entries, sorted by their first offset; null where the
    /// module's unwind information is not known.
    pdata: ?[]const u8 = null,
    /// The frame is the thread's own, stopped at any instruction, where its
    /// callers are at the one after a call; `.pdata`'s unwinder does not ask.
    is_top: bool = false,
    /// Where the frames of its functions are, by the debug information; not
    /// for one with `.pdata`.
    frames: x86_frames.Table = .{},
    /// The process's modules, which a return address is in; x86.
    images: []const Range = &.{},
};

/// Steps out of a frame by the return address at the stack pointer;
/// `uwnd_step_moduleless`.
pub fn stepModuleless(arch: Arch, map: *const MemoryMap, regs: []u8) StepResult {
    const info = arch_mod.infoFromArch(arch);
    const addr_size = arch.byteSize();
    const sp = arch_mod.spFromBlock(info, regs);
    var buf: [8]u8 = @splat(0);
    if (addr_size == 0 or map.read(sp, buf[0..addr_size]) != addr_size) return .missed(sp, addr_size);
    const new_ip = std.mem.readInt(u64, &buf, .little);
    _ = arch_mod.writeIp(info, regs, new_ip);
    _ = arch_mod.writeSp(info, regs, sp +% addr_size);
    return .{ .status = .good };
}

/// Steps `regs` from a frame to its caller's with `unwinder`; `cfa` gets
/// the frame's canonical frame address, the stack pointer before the call
/// that made it, which is the caller's; the reference gives the frame's own.
/// Where the step fails `regs` may be changed in part. `tls_vaddr` is the
/// module's thread-local storage, which the reference's `.eh_frame` unwinder reads.
/// `uwnd_step`.
pub fn step(unwinder: Unwinder, arch: Arch, map: *const MemoryMap, module: ModuleInfo, tls_vaddr: u64, regs: []u8, cfa: *u64) StepResult {
    _ = tls_vaddr;
    const r = switch (unwinder) {
        .null => stepModuleless(arch, map, regs),
        .pe_x64 => pe_x64.step(arch, map, module, regs),
        .pe_x86 => pe_x86.step(map, module, regs),
        .elf_x64 => elf_x64.step(map, module, regs),
    };
    if (r.status == .good) cfa.* = arch_mod.spFromBlock(arch_mod.infoFromArch(arch), regs);
    return r;
}

test {
    _ = MemoryMap;
    _ = pe_x64;
    _ = x86_frames;
    _ = elf_x64;
    _ = @import("_test/elf_x64.zig");
    _ = @import("_test/x86_frames.zig");
    _ = @import("_test/x86.zig");
    _ = entry;
    _ = @import("_test/unwind.zig");
}
