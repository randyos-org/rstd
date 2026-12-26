//! Windows's Debugger Engine: the engine of WinDbg, `dbgeng.dll` of
//! System32, which every Windows 10 and later has. It runs a program or
//! attaches to one, stops it at breakpoints, steps by source lines or by
//! instructions and walks its stacks; dbghelp, which it loads, knows the
//! program's symbols (`symbols.zig`, `types.zig`). Moved from zfls's debug
//! adapter (cesiumlang/zfls at a294e823, `src/dap/dbgeng.zig`; MIT).
//!
//! The engine is one for the process: one `Engine` at a time, and every
//! call from the thread that made it.

const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const dll = @import("../../../dll.zig");
const Dbghelp = @import("Dbghelp.zig");
const Events = @import("Events.zig");
const Output = @import("Output.zig");
const breakpoints = @import("breakpoints.zig");
const code = @import("code.zig");
const kernel_mod = @import("kernel.zig");
const memory = @import("memory.zig");
const modules_mod = @import("modules.zig");
const run = @import("run.zig");
const start = @import("start.zig");
const symbols_mod = @import("symbols.zig");
const types = @import("types.zig");
const wide = @import("wide.zig");
const wow64_mod = @import("wow64.zig");

const Allocator = std.mem.Allocator;
const dbg = win32.system.diagnostics.debug;
const kernel32 = win32.kernel32;
const HANDLE = win32.foundation.HANDLE;
const HRESULT = win32.zig.HRESULT;

const Engine = @This();

pub const Error = wide.Error || error{
    /// A call of the engine's failed; `failure` is its answer.
    EngineFailed,
};

pub const InitError = Error || error{
    /// This Windows has no `dbgeng.dll`, or one without what is used here.
    NoDebuggerEngine,
};

/// What the program's code runs on, as its frames, registers and pointers
/// are shown: a 32-bit program's on 64-bit Windows is `x86`.
pub const Machine = enum {
    x86,
    x64,
    arm64,

    pub fn pointerSize(m: Machine) u32 {
        return switch (m) {
            .x86 => 4,
            .x64, .arm64 => 8,
        };
    }
};

pub const Thread = struct {
    /// The engine's.
    id: u32,
    /// Windows's.
    system_id: u32,
};

pub const Frame = struct {
    /// The function's name, without its module's; empty where unknown.
    name: []const u8,
    module: []const u8,
    /// The bytes from the function's start.
    displacement: u64,
    file: ?[]const u8,
    line: u32,
    instruction: u64,
    /// An address in the instruction the frame is at: a caller's is at its
    /// call, before the return address.
    place: u64,
    frame_offset: u64,
    stack_offset: u64,
};

/// Where the program's symbols are, but beside it and where its image says.
pub const SymbolFolders = struct {
    /// Folders with the files themselves.
    folders: []const []const u8 = &.{},
    /// Folders laid out as symbol stores (`x.pdb/GUIDAGE/x.pdb`). System32's
    /// dbghelp has no symbol server to read them, so that they are looked
    /// into here (`modules.zig`), and nothing is ever fetched.
    stores: []const []const u8 = &.{},
    /// Puts a kernel dump's PDB that no folder has in one of `stores`.
    fetch: ?Fetch = null,

    pub const Fetch = struct { ctx: *anyopaque, call: *const fn (ctx: *anyopaque, pdb: modules_mod.Pdb) void };
};

const system_only: win32.system.library_loader.LOAD_LIBRARY_FLAGS = .{ .LOAD_LIBRARY_SEARCH_SYSTEM32 = 1 };

gpa: Allocator,
client: *dbg.IDebugClient5,
control: *dbg.IDebugControl4,
symbols: *dbg.IDebugSymbols3,
system: *dbg.IDebugSystemObjects4,
registers: *dbg.IDebugRegisters2,
data: *dbg.IDebugDataSpaces4,
help: Dbghelp,
/// What the program says with `OutputDebugString`.
output: *Output,
/// The modules it loads.
events: *Events,
/// The engine's handle of the program, which dbghelp knows it by.
process: ?HANDLE = null,
/// A handle of our own, for the exit code once the engine's is closed.
own_handle: ?HANDLE = null,
machine: Machine = .x64,
/// A 32-bit program on 64-bit Windows.
wow64: bool = false,
/// The program ran before: the end lets it go.
attached: bool = false,
/// A crash dump: it does not run.
dump: bool = false,
/// A dump of a kernel, whose threads are the machine's processors.
kernel: bool = false,
/// The folders given, in `config`.
folders: SymbolFolders = .{},
config: std.heap.ArenaAllocator,
/// The modules whose symbols were looked for in the stores, by base.
known: std.ArrayList(u64) = .empty,
/// The modules whose PDBs `folders.fetch` was asked for, by base.
asked: std.ArrayList(u64) = .empty,
/// The folders a dump's modules were looked for in, in `config`.
looked_in: std.ArrayList([]const u8) = .empty,
/// The frames of `frames_thread` at this stop, in `stop_arena`.
stop_arena: std.heap.ArenaAllocator,
frames_thread: ?u32 = null,
frames: []const Frame = &.{},
/// The 32-bit registers of `frames_thread`, where the engine has not them.
wow64_context: ?wow64_mod.Context = null,
/// The frame `select` chose.
selected: struct { frame_offset: u64 = 0, virtual_frame: ?u64 = null } = .{},
/// What runs: `run.zig`'s.
state: run.State = .{},
/// The answer of the engine's last failed call.
failure: u32 = 0,

/// Loads the engine.
pub fn init(gpa: Allocator) InitError!Engine {
    var engine_dll = try load(L("dbgeng.dll"));
    var help_dll = try load(L("dbghelp.dll"));
    const create = engine_dll.lookup(*const @TypeOf(win32.dbgeng.DebugCreate), "DebugCreate") orelse return error.NoDebuggerEngine;
    const help = Dbghelp.from(&help_dll) orelse return error.NoDebuggerEngine;
    const output = try gpa.create(Output);
    errdefer gpa.destroy(output);
    output.* = .{ .gpa = gpa };
    const events = try gpa.create(Events);
    errdefer gpa.destroy(events);
    events.* = .{};

    var raw: *anyopaque = undefined;
    if (!ok(create(dbg.IID_IDebugClient5, &raw))) return error.NoDebuggerEngine;
    const client: *dbg.IDebugClient5 = @ptrCast(@alignCast(raw));
    errdefer _ = client.IUnknown.Release();
    const control = try query(client, dbg.IDebugControl4, dbg.IID_IDebugControl4);
    errdefer _ = control.IUnknown.Release();
    const symbols = try query(client, dbg.IDebugSymbols3, dbg.IID_IDebugSymbols3);
    errdefer _ = symbols.IUnknown.Release();
    const system = try query(client, dbg.IDebugSystemObjects4, dbg.IID_IDebugSystemObjects4);
    errdefer _ = system.IUnknown.Release();
    const registers = try query(client, dbg.IDebugRegisters2, dbg.IID_IDebugRegisters2);
    errdefer _ = registers.IUnknown.Release();
    const data = try query(client, dbg.IDebugDataSpaces4, dbg.IID_IDebugDataSpaces4);
    _ = client.SetOutputCallbacksWide(output.callbacks());
    _ = client.SetEventCallbacksWide(events.callbacks());
    _ = client.SetOutputMask(dbg.DEBUG_OUTPUT_DEBUGGEE);
    return .{
        .gpa = gpa,
        .client = client,
        .control = control,
        .symbols = symbols,
        .system = system,
        .registers = registers,
        .data = data,
        .help = help,
        .output = output,
        .events = events,
        .config = .init(gpa),
        .stop_arena = .init(gpa),
    };
}

const L = std.unicode.utf8ToUtf16LeStringLiteral;

/// System32's `name`, and what it loads from there too; kept loaded.
fn load(name: [*:0]const u16) error{NoDebuggerEngine}!dll.WinDll {
    return .{ .handle = kernel32.LoadLibraryExW(name, null, system_only) orelse return error.NoDebuggerEngine };
}

fn query(client: *dbg.IDebugClient5, comptime T: type, iid: *const win32.zig.Guid) error{NoDebuggerEngine}!*T {
    var raw: *anyopaque = undefined;
    if (!ok(client.IUnknown.QueryInterface(iid, &raw))) return error.NoDebuggerEngine;
    return @ptrCast(@alignCast(raw));
}

/// Ends the program, or lets go one attached to, and frees the engine.
pub fn deinit(e: *Engine) void {
    if (e.own_handle) |h| _ = kernel32.CloseHandle(h);
    _ = e.client.EndSession(if (e.dump) dbg.DEBUG_END_PASSIVE else if (e.attached) dbg.DEBUG_END_ACTIVE_DETACH else dbg.DEBUG_END_ACTIVE_TERMINATE);
    _ = e.client.SetOutputCallbacksWide(null);
    _ = e.client.SetEventCallbacksWide(null);
    _ = e.data.IUnknown.Release();
    _ = e.registers.IUnknown.Release();
    _ = e.system.IUnknown.Release();
    _ = e.symbols.IUnknown.Release();
    _ = e.control.IUnknown.Release();
    _ = e.client.IUnknown.Release();
    e.output.deinit();
    e.gpa.destroy(e.output);
    e.gpa.destroy(e.events);
    e.known.deinit(e.gpa);
    e.asked.deinit(e.gpa);
    e.looked_in.deinit(e.gpa);
    e.config.deinit();
    e.stop_arena.deinit();
}

pub fn ok(hr: HRESULT) bool {
    return @as(i32, @bitCast(hr)) >= 0;
}

/// Keeps a failed call's answer.
pub fn check(e: *Engine, hr: HRESULT) error{EngineFailed}!void {
    if (ok(hr)) return;
    e.failure = @bitCast(hr);
    return error.EngineFailed;
}

// starting, attaching and crash dumps (start.zig)
pub const Launch = start.Launch;
pub const StartError = start.StartError;
pub const launch = start.launch;
pub const attach = start.attach;
pub const openDump = start.openDump;
pub const processId = start.processId;

// running and stopping (run.zig)
pub const Stop = run.Stop;
pub const Resume = run.Resume;
pub const Unit = run.Unit;
pub const Exception = run.Exception;
pub const go = run.go;
pub const goOn = run.goOn;
pub const eventText = run.eventText;
pub const breakOnThrow = run.breakOnThrow;
pub const wait = run.wait;
pub const interrupt = run.interrupt;
pub const terminate = run.terminate;
pub const detach = run.detach;
pub const setInstruction = run.setInstruction;

// breakpoints (breakpoints.zig)
pub const Breakpoint = breakpoints.Breakpoint;
pub const breakAtLine = breakpoints.atLine;
pub const breakAtSymbol = breakpoints.atSymbol;
pub const breakAtAddress = breakpoints.atAddress;
pub const breakOnData = breakpoints.onData;
pub const breakpointAddress = breakpoints.address;
pub const removeBreakpoint = breakpoints.remove;

// memory, registers, the engine's own expressions (memory.zig)
pub const Register = memory.Register;
pub const Number = memory.Number;
pub const read = memory.read;
pub const write = memory.write;
pub const registerValue = memory.registerValue;
pub const allRegisters = memory.allRegisters;
pub const setRegister = memory.setRegister;
pub const evaluate = memory.evaluate;

// instructions (code.zig)
pub const Instruction = code.Instruction;
pub const nearInstruction = code.nearInstruction;
pub const disassemble = code.disassemble;

// modules and their sources (modules.zig)
pub const Module = modules_mod.Module;
pub const modules = modules_mod.modules;
pub const moduleBase = modules_mod.moduleBase;
pub const sources = modules_mod.sources;
pub const findSymbols = modules_mod.findSymbols;
pub const Pdb = modules_mod.Pdb;

// a kernel's dump (kernel.zig)
pub const bugCheck = kernel_mod.bugCheck;

// lines, variables and names (symbols.zig)
pub const Variable = symbols_mod.Variable;
pub const Place = symbols_mod.Place;
pub const LineAddress = symbols_mod.LineAddress;
pub const lineAddress = symbols_mod.lineAddress;
pub const lastLineAt = symbols_mod.lastLineAt;
pub const variables = symbols_mod.variables;
pub const global = symbols_mod.global;
pub const globalsNamed = symbols_mod.globalsNamed;
pub const symbolAt = symbols_mod.symbolAt;
pub const Symbol = symbols_mod.Symbol;
pub const sourceAt = symbols_mod.sourceAt;
pub const startsLine = symbols_mod.startsLine;
pub const afterPrologue = symbols_mod.afterPrologue;

// types (types.zig)
pub const Type = types.Type;
pub const Shape = types.Shape;
pub const Member = types.Member;
pub const shape = types.shape;
pub const typeName = types.typeName;
pub const symbolName = types.symbolName;
pub const Base = types.Base;
pub const members = types.members;
pub const enumName = types.enumName;
pub const enumValue = types.enumValue;
pub const typeNamed = types.typeNamed;
pub const definition = types.definition;
pub const typeInfo = types.typeInfo;

/// The program's threads, in `a`.
pub fn threads(e: *Engine, a: Allocator) Error![]Thread {
    var n: u32 = 0;
    try e.check(e.system.GetNumberThreads(&n));
    const ids = try a.alloc(u32, n);
    const system_ids = try a.alloc(u32, n);
    if (n != 0) try e.check(e.system.GetThreadIdsByIndex(0, n, ids.ptr, system_ids.ptr));
    const out = try a.alloc(Thread, n);
    for (out, ids, system_ids) |*t, id, s| t.* = .{ .id = id, .system_id = if (e.kernel) id + 1 else s };
    return out;
}

/// The engine's thread of Windows's `system_id`; null for none. A
/// processor, which has none, is known by its number and one.
pub fn threadOf(e: *Engine, system_id: u32) ?u32 {
    var id: u32 = 0;
    if (e.kernel) return if (system_id != 0 and ok(e.system.GetNumberThreads(&id)) and system_id <= id) system_id - 1 else null;
    return if (ok(e.system.GetThreadIdBySystemId(system_id, &id))) id else null;
}

/// The most frames of a stack read.
pub const max_frames = 512;

/// The frames of `thread`, innermost first, kept until the program goes on.
pub fn stack(e: *Engine, thread: u32) Error![]const Frame {
    if (e.frames_thread == thread) return e.frames;
    try run.useThread(e, thread);
    e.frames_thread = null;
    const a = e.stop_arena.allocator();
    const raw = try a.alloc(dbg.DEBUG_STACK_FRAME, max_frames);
    var filled: u32 = 0;
    e.wow64_context = wow64_mod.context(e);
    try e.check(if (e.wow64_context) |*c|
        e.control.GetContextStackTrace(c, @sizeOf(wow64_mod.Context), raw.ptr, max_frames, null, 0, 0, &filled)
    else
        e.control.GetStackTrace(0, 0, 0, raw.ptr, max_frames, &filled));
    if (e.kernel) {
        const at = try a.alloc(u64, filled);
        for (at, raw[0..filled]) |*d, f| d.* = f.InstructionOffset;
        try kernel_mod.fetchFor(e, at);
    }
    const out = try a.alloc(Frame, filled);
    for (raw[0..filled], out, 0..) |f, *o, i| {
        const place = if (i > 0 and f.InstructionOffset > 0) f.InstructionOffset - 1 else f.InstructionOffset;
        o.* = .{ .name = "", .module = "", .displacement = 0, .file = null, .line = 0, .instruction = f.InstructionOffset, .place = place, .frame_offset = f.FrameOffset, .stack_offset = f.StackOffset };
        if (try e.symbolAt(a, place)) |s| {
            o.name = s.name;
            o.module = s.module;
            o.displacement = s.displacement + (f.InstructionOffset - place);
        }
        if (try e.sourceAt(a, place)) |s| {
            o.file = s.file;
            o.line = s.line;
        }
    }
    e.frames = out;
    e.frames_thread = thread;
    return out;
}

/// Puts what is read of registers, variables and expressions in frame
/// `index` of `thread`; false where there is none.
pub fn select(e: *Engine, thread: u32, index: u32) Error!bool {
    const frames = try e.stack(thread);
    if (index >= frames.len) return false;
    try run.useThread(e, thread);
    if (e.wow64_context) |*c| try e.check(e.symbols.SetScope(0, null, c, @sizeOf(wow64_mod.Context)));
    try e.check(e.symbols.SetScopeFrameByIndex(index));
    e.selected = .{ .frame_offset = frames[index].frame_offset };
    // by the call, not the return address, which may be in another block
    var f = std.mem.zeroes(dbg.IMAGEHLP_STACK_FRAME);
    f.InstructionOffset = frames[index].place;
    f.FrameOffset = frames[index].frame_offset;
    f.StackOffset = frames[index].stack_offset;
    _ = e.help.SymSetContext(e.process, &f, null);
    return true;
}

/// Forgets what was read at the last stop.
pub fn forgetStop(e: *Engine) void {
    e.frames_thread = null;
    e.frames = &.{};
    _ = e.stop_arena.reset(.retain_capacity);
}

/// Whether the program has the engine's thread `id` still.
pub fn threadIsThere(e: *Engine, id: u32) bool {
    var n: u32 = 0;
    if (!ok(e.system.GetNumberThreads(&n))) return false;
    for (0..n) |i| {
        var found: [1]u32 = undefined;
        if (ok(e.system.GetThreadIdsByIndex(@intCast(i), 1, &found, null)) and found[0] == id) return true;
    }
    return false;
}

test {
    if (sysinfo.target.cpu.arch == .x86_64) _ = @import("_test/engine.zig");
    if (sysinfo.target.cpu.arch == .x86_64) _ = @import("_test/kernel.zig");
}
