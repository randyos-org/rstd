//! What a kernel's dump has in place of a program's: a bug check, and
//! drivers, whose PDBs only a symbol server has. Part of `Engine`: each
//! function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const wincontext = @import("../../../arch/x64/wincontext.zig");
const format = @import("../../../kerneldump/format.zig");
const BugCheck = @import("../../../kerneldump/bugcheck.zig").BugCheck;
const Engine = @import("Engine.zig");
const modules = @import("modules.zig");
const run = @import("run.zig");
const wide = @import("wide.zig");

const Allocator = std.mem.Allocator;
const Error = Engine.Error;
const ok = Engine.ok;
const dbg = win32.system.diagnostics.debug;
const fs = win32.storage.file_system;
const kernel32 = win32.kernel32;

/// Whether what the engine opened is a kernel.
pub fn isKernel(e: *Engine) bool {
    var class: u32 = 0;
    var qualifier: u32 = 0;
    return ok(e.control.GetDebuggeeType(&class, &qualifier)) and class == dbg.DEBUG_CLASS_KERNEL;
}

/// Where the kernel itself is.
pub fn kernelBase(e: *Engine) ?u64 {
    var base: u64 = 0;
    return if (ok(e.data.ReadDebuggerData(dbg.DEBUG_DATA_KernBase, &base, @sizeOf(u64), null)) and base != 0) base else null;
}

/// Why Windows stopped the machine; null where the dump has no bug check.
pub fn bugCheck(e: *Engine) ?BugCheck {
    var b: BugCheck = .{ .code = 0, .parameters = @splat(0) };
    const p = &b.parameters;
    if (!e.kernel or !ok(e.control.ReadBugCheckData(&b.code, &p[0], &p[1], &p[2], &p[3])) or b.code == 0) return null;
    return b;
}

/// Goes to the processor that made the bug check, the one with the
/// registers of the header of the dump at `path`; the engine is at the
/// first. As it was where none has them.
pub fn selectStopped(e: *Engine, path: []const u8) Error!void {
    var arena: std.heap.ArenaAllocator = .init(e.gpa);
    defer arena.deinit();
    const c = headerContext(try wide.from(arena.allocator(), path)) orelse return;
    const first = e.state.thread;
    for (try e.threads(arena.allocator())) |t| {
        try run.useThread(e, t.id);
        var rip: u64 = 0;
        var rsp: u64 = 0;
        if (!ok(e.registers.GetInstructionOffset(&rip)) or !ok(e.registers.GetStackOffset(&rsp))) continue;
        if (rip != c.rip or rsp != c.gpr[4]) continue;
        e.state.thread = t.id;
        return;
    }
    try run.useThread(e, first);
}

fn headerContext(path: [:0]const u16) ?wincontext.Layout {
    const h = kernel32.CreateFileW(path, .{ .FILE_READ_DATA = 1 }, .{ .READ = 1, .WRITE = 1, .DELETE = 1 }, null, fs.OPEN_EXISTING, .{}, null);
    if (h == win32.foundation.INVALID_HANDLE_VALUE) return null;
    defer _ = kernel32.CloseHandle(h);
    var bytes: [@sizeOf(format.Header)]u8 = undefined;
    var n: u32 = 0;
    if (kernel32.ReadFile(h, &bytes, bytes.len, &n, null) == 0 or n != bytes.len) return null;
    const record = bytes[@offsetOf(format.Header, "context_record")..];
    return std.mem.bytesToValue(wincontext.Layout, record[0..@sizeOf(wincontext.Layout)]);
}

/// Has the PDBs fetched that no folder has, of the modules `addresses` are
/// in; each module once.
pub fn fetchFor(e: *Engine, addresses: []const u64) Error!void {
    const fetch = e.folders.fetch orelse return;
    if (!e.kernel) return;
    var arena: std.heap.ArenaAllocator = .init(e.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var any = false;
    for (addresses) |address| {
        const base = e.moduleBase(address) orelse continue;
        if (std.mem.findScalar(u64, e.asked.items, base) != null) continue;
        try e.asked.append(e.gpa, base);
        // the engine looks for a module's symbols once one is asked for
        _ = try e.symbolAt(a, address);
        if (hasSymbols(e, base)) continue;
        const pdb = try modules.pdbOf(e, a, base) orelse continue;
        fetch.call(fetch.ctx, pdb);
        any = try modules.fromStores(e, a, base, pdb) or any;
    }
    if (any) modules.reload(e);
}

fn hasSymbols(e: *Engine, module: u64) bool {
    var base = module;
    var p: [1]dbg.DEBUG_MODULE_PARAMETERS = undefined;
    if (!ok(e.symbols.GetModuleParameters(1, @ptrCast(&base), 0, &p))) return true;
    return switch (p[0].SymbolType) {
        dbg.DEBUG_SYMTYPE_NONE, dbg.DEBUG_SYMTYPE_EXPORT, dbg.DEBUG_SYMTYPE_DEFERRED => false,
        else => true,
    };
}
