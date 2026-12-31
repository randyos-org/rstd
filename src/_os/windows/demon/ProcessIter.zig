//! The system's processes, by name and ID; `dmn_process_iter_*` of the RAD
//! Debugger's `src/win32/demon/win32_demon.c`, commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools. Apart from
//! `Demon`, as it needs no x64.

const ProcessIter = @This();

const std = @import("std");
const win32 = @import("win32");
const demon = @import("../../../demon/__root__.zig");

const kernel32 = win32.kernel32;
const tool_help = win32.system.diagnostics.tool_help;
const HANDLE = win32.foundation.HANDLE;
const Allocator = std.mem.Allocator;

snapshot: HANDLE,
count: u64 = 0,

pub fn init() ProcessIter {
    return .{ .snapshot = kernel32.CreateToolhelp32Snapshot(.{ .SNAPPROCESS = 1 }, 0) };
}

pub fn deinit(it: *ProcessIter) void {
    _ = kernel32.CloseHandle(it.snapshot);
}

/// The next process, its name in `arena`.
pub fn next(it: *ProcessIter, arena: Allocator) Allocator.Error!?demon.ProcessInfo {
    var entry = std.mem.zeroes(tool_help.PROCESSENTRY32W);
    entry.dwSize = @sizeOf(tool_help.PROCESSENTRY32W);
    const ok = if (it.count == 0) kernel32.Process32FirstW(it.snapshot, &entry) else kernel32.Process32NextW(it.snapshot, &entry);
    it.count += 1;
    if (ok == 0) return null;
    const name = std.unicode.utf16LeToUtf8Alloc(arena, std.mem.sliceTo(&entry.szExeFile, 0)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => try arena.dupe(u8, ""),
    };
    return .{ .name = name, .pid = entry.th32ProcessID };
}
