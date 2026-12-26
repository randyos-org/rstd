//! Starting a program under the engine, attaching to one that runs, and
//! opening a crash dump. Part of `Engine`: each function takes it as `e`.

const std = @import("std");
const win32 = @import("win32");
const Engine = @import("Engine.zig");
const kernel = @import("kernel.zig");
const run = @import("run.zig");
const wide = @import("wide.zig");

const dbg = win32.system.diagnostics.debug;
const kernel32 = win32.kernel32;
const threading = win32.system.threading;
const HANDLE = win32.foundation.HANDLE;
const ok = Engine.ok;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

pub const Launch = struct {
    /// Its path.
    program: []const u8,
    /// The program and its arguments, each quoted as needed.
    command_line: []const u8,
    cwd: ?[]const u8 = null,
    /// A console window of its own. Else it is in this process's, or has
    /// none where there is none.
    new_console: bool = false,
    /// What it reads and writes, inherited by it alone; not for a new
    /// console, which it then reads and writes.
    input: ?HANDLE = null,
    output: ?HANDLE = null,
};

pub const StartError = Engine.Error || error{
    /// The program did not get as far as its first instruction.
    NeverStarted,
};

/// How long a program may take to get to its first instruction, in
/// milliseconds.
const start_limit = 60_000;

const options: u32 = dbg.DEBUG_ENGOPT_INITIAL_BREAK | dbg.DEBUG_ENGOPT_FINAL_BREAK;

/// Starts `l` and stops before its first instruction.
pub fn launch(e: *Engine, folders: Engine.SymbolFolders, l: Launch) StartError!void {
    const a = e.config.allocator();
    try configure(e, folders, l.program);
    const cmd = try wide.from(a, l.command_line);
    const cwd = if (l.cwd) |d| try wide.from(a, d) else null;
    var flags: u32 = @bitCast(threading.DEBUG_ONLY_THIS_PROCESS);
    if (l.new_console) flags |= @bitCast(threading.CREATE_NEW_CONSOLE) else if (kernel32.GetConsoleCP() == 0) flags |= @bitCast(threading.CREATE_NO_WINDOW);
    var create: dbg.DEBUG_CREATE_PROCESS_OPTIONS = .{
        .CreateFlags = flags,
        .EngCreateFlags = if (l.output != null) dbg.DEBUG_ECREATE_PROCESS_INHERIT_HANDLES else dbg.DEBUG_ECREATE_PROCESS_DEFAULT,
        .VerifierFlags = 0,
        .Reserved = 0,
    };
    {
        // the engine takes no handles for it: this process's are lent
        const lent: Lent = .begin(&.{ .{ .INPUT_HANDLE, l.input }, .{ .OUTPUT_HANDLE, l.output }, .{ .ERROR_HANDLE, l.output } });
        defer lent.end();
        try e.check(e.client.CreateProcess2Wide(0, cmd.ptr, &create, @sizeOf(dbg.DEBUG_CREATE_PROCESS_OPTIONS), if (cwd) |d| d.ptr else null, null));
        try firstStop(e);
    }
    try started(e);
    // a 32-bit program breaks once more, in its own `ntdll`
    if (e.wow64) {
        if (!try run.toBreak(e, start_limit)) return error.NeverStarted;
        run.selectMachine(e);
    }
}

/// Attaches to the process `pid` and stops it; the end lets it go.
pub fn attach(e: *Engine, folders: Engine.SymbolFolders, pid: u32) StartError!void {
    try configure(e, folders, "");
    e.attached = true;
    try e.check(e.client.AttachProcess(0, pid, dbg.DEBUG_ATTACH_DEFAULT));
    // it goes on even if this process ends without letting it go
    _ = e.client.AddProcessOptions(dbg.DEBUG_PROCESS_DETACH_ON_EXIT);
    try firstStop(e);
    try started(e);
    // the thread stopped is Windows's, made to break in
    const list = try e.threads(e.config.allocator());
    if (list.len != 0) e.state.thread = list[0].id;
}

/// Opens the crash dump `path`, stopped where it was written.
pub fn openDump(e: *Engine, folders: Engine.SymbolFolders, path: []const u8) StartError!void {
    try configure(e, folders, path);
    e.dump = true;
    try e.check(e.client.OpenDumpFileWide(try wide.from(e.config.allocator(), path), 0));
    try firstStop(e);
    try started(e);
    if (e.kernel) try kernel.selectStopped(e, path);
}

/// The standard handles of this process, another's meanwhile.
const Lent = struct {
    const Kind = win32.system.console.STD_HANDLE;
    const count = 3;

    kinds: [count]Kind,
    old: [count]?HANDLE,
    set: [count]bool,

    fn begin(list: *const [count]struct { Kind, ?HANDLE }) Lent {
        var out: Lent = .{ .kinds = undefined, .old = @splat(null), .set = @splat(false) };
        for (list, 0..) |item, i| {
            out.kinds[i] = item[0];
            const h = item[1] orelse continue;
            out.old[i] = kernel32.GetStdHandle(item[0]);
            out.set[i] = true;
            _ = kernel32.SetHandleInformation(h, 1, .{ .INHERIT = 1 });
            _ = kernel32.SetStdHandle(item[0], h);
        }
        return out;
    }

    fn end(l: *const Lent) void {
        for (l.kinds, l.old, l.set) |k, h, set| if (set) {
            const lent = kernel32.GetStdHandle(k);
            _ = kernel32.SetStdHandle(k, h);
            _ = kernel32.SetHandleInformation(lent, 1, .{});
        };
    }
};

fn firstStop(e: *Engine) StartError!void {
    const hr = e.control.WaitForEvent(0, start_limit);
    try e.check(hr);
    if (@as(u32, @bitCast(hr)) != 0) return error.NeverStarted;
}

/// What the engine is told before there is a program.
fn configure(e: *Engine, folders: Engine.SymbolFolders, program: []const u8) Engine.Error!void {
    const a = e.config.allocator();
    e.folders = .{ .folders = try copies(a, folders.folders), .stores = try copies(a, folders.stores), .fetch = folders.fetch };
    try e.check(e.control.AddEngineOptions(options));
    _ = e.control.SetExpressionSyntax(dbg.DEBUG_EXPR_CPLUSPLUS);
    _ = e.symbols.AddSymbolOptions(dbg.SYMOPT_LOAD_LINES | dbg.SYMOPT_NO_PROMPTS | dbg.SYMOPT_FAIL_CRITICAL_ERRORS | dbg.SYMOPT_DISABLE_SYMSRV_AUTODETECT | dbg.SYMOPT_AUTO_PUBLICS);
    // names of the program's language as they are written
    _ = e.symbols.RemoveSymbolOptions(dbg.SYMOPT_CASE_INSENSITIVE);
    // the machine's own path (`srv*`, `_NT_SYMBOL_PATH`) is replaced
    var path: std.ArrayList(u8) = .empty;
    if (std.Io.Dir.path.dirname(program)) |dir| try path.appendSlice(a, dir);
    for (e.folders.folders) |f| {
        if (path.items.len != 0) try path.append(a, ';');
        try path.appendSlice(a, f);
    }
    if (path.items.len == 0) try path.append(a, '.');
    _ = e.symbols.SetSymbolPathWide(try wide.from(a, try wide.backslashed(a, path.items)));
}

fn copies(a: std.mem.Allocator, list: []const []const u8) Engine.Error![]const []const u8 {
    const out = try a.alloc([]const u8, list.len);
    for (out, list) |*d, s| d.* = try a.dupe(u8, s);
    return out;
}

/// What is known once there is a program.
fn started(e: *Engine) Engine.Error!void {
    e.kernel = e.dump and kernel.isKernel(e);
    var h: u64 = 0;
    try e.check(e.system.GetCurrentProcessHandle(&h));
    e.process = @ptrFromInt(@as(usize, @intCast(h)));
    var pid: u32 = 0;
    if (!e.dump and ok(e.system.GetCurrentProcessSystemId(&pid))) {
        e.own_handle = kernel32.OpenProcess(.{ .QUERY_LIMITED_INFORMATION = 1 }, 0, pid);
    }
    var actual: u32 = 0;
    _ = e.control.GetActualProcessorType(&actual);
    const info = win32.system.system_information;
    e.wow64 = isWow64(e);
    e.machine = if (e.wow64) .x86 else switch (actual) {
        @backingInt(info.IMAGE_FILE_MACHINE_I386) => .x86,
        @backingInt(info.IMAGE_FILE_MACHINE_ARM64) => .arm64,
        else => .x64,
    };
    run.selectMachine(e);
    _ = e.system.GetCurrentThreadId(&e.state.thread);
    try e.findSymbols();
    // the kernel itself, which all else is read by
    if (e.kernel) if (kernel.kernelBase(e)) |base| try kernel.fetchFor(e, &.{base});
}

/// A dump has no process to ask, but `wow64.dll` is in each such program.
fn isWow64(e: *Engine) bool {
    if (e.dump) return ok(e.symbols.GetModuleByModuleNameWide(L("wow64"), 0, null, null));
    var is_32: i32 = 0;
    if (e.own_handle) |own| _ = kernel32.IsWow64Process(own, &is_32);
    return is_32 != 0;
}

/// The ID of the process, Windows's.
pub fn processId(e: *Engine) u32 {
    var pid: u32 = 0;
    _ = e.system.GetCurrentProcessSystemId(&pid);
    return pid;
}
