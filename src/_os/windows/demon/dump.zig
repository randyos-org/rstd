//! Writing a minidump of a debugged process that is stopped, with Windows's
//! `MiniDumpWriteDump`. The reference only reads them.

const std = @import("std");
const win32 = @import("win32");
const context = @import("context.zig");
const wow64 = @import("dump_wow64.zig");
const Entity = @import("entity.zig").Entity;

const kernel32 = win32.kernel32;
const debug = win32.system.diagnostics.debug;
const HANDLE = win32.foundation.HANDLE;
const Allocator = std.mem.Allocator;

/// The exception a process is stopped at.
pub const Exception = struct {
    code: u32,
    flags: u32 = 0,
    address: u64 = 0,
    parameters: []const u64 = &.{},
};

pub const Error = error{
    /// The handle is of no process, or the thread of none of its own.
    NoSuchProcess,
    /// Windows could not write it: the file, or the process's memory.
    DumpFailed,
} || Allocator.Error;

/// Threads, their stacks and what those point to, the modules with their
/// global variables, and nothing else the process allocated.
const small: debug.MINIDUMP_TYPE = .{
    .WithDataSegs = 1,
    .WithUnloadedModules = 1,
    .WithIndirectlyReferencedMemory = 1,
    .WithProcessThreadData = 1,
    .WithThreadInfo = 1,
    .IgnoreInaccessibleMemory = 1,
};

const full: debug.MINIDUMP_TYPE = .{
    .WithFullMemory = 1,
    .WithUnloadedModules = 1,
    .WithFullMemoryInfo = 1,
    .WithThreadInfo = 1,
    .IgnoreInaccessibleMemory = 1,
};

/// `Demon.writeDump`.
pub fn write(gpa: Allocator, process: *Entity, thread: ?*Entity, file: HANDLE, exception: ?Exception, full_memory: bool) Error!void {
    const p = process.handle orelse return error.NoSuchProcess;
    var record = std.mem.zeroes(debug.EXCEPTION_RECORD);
    var pointers: debug.EXCEPTION_POINTERS = .{ .ExceptionRecord = &record, .ContextRecord = null };
    var info: debug.MINIDUMP_EXCEPTION_INFORMATION = .{ .ThreadId = 0, .ExceptionPointers = &pointers, .ClientPointers = 0 };
    const c = try context.Ctx.init(gpa, context.ctx_x64_all) orelse return error.DumpFailed;
    defer c.deinit(gpa);
    const with = if (exception) |e| have: {
        const t = thread orelse return error.NoSuchProcess;
        if (kernel32.GetThreadContext(t.handle, c.ctx) == 0) return error.DumpFailed;
        const n = @min(e.parameters.len, record.ExceptionInformation.len);
        record.ExceptionCode = @fromBackingInt(@bitCast(e.code));
        record.ExceptionFlags = e.flags;
        record.ExceptionAddress = @ptrFromInt(@as(usize, @intCast(e.address)));
        record.NumberParameters = @intCast(n);
        @memcpy(record.ExceptionInformation[0..n], e.parameters[0..n]);
        pointers.ContextRecord = c.ctx;
        info.ThreadId = @intCast(t.id);
        break :have true;
    } else false;
    const kind = if (full_memory) full else small;
    var extra: wow64.Extra = if (process.arch == .x86 and !full_memory) try .init(gpa, process) else .{};
    defer extra.deinit(gpa);
    var callback = extra.callback();
    const more = extra.ranges.len != 0;
    if (win32.dbghelp.MiniDumpWriteDump(p, @intCast(process.id), file, kind, if (with) &info else null, null, if (more) &callback else null) == 0) return error.DumpFailed;
}
