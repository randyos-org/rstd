//! The session's start and end: what the adapter offers, `launch` and
//! `attach`, and letting go.

const std = @import("std");
const win32 = @import("win32");
const Server = @import("../../../../dap/Server.zig");
const types = @import("../../../../dap/types.zig");
const Adapter = @import("Adapter.zig");
const Engine = @import("../Engine.zig");
const Program = @import("Program.zig");
const running = @import("running.zig");
const wide = @import("../wide.zig");

const Allocator = std.mem.Allocator;
const Error = Adapter.Error;
const Request = Server.Request;
const kernel32 = win32.kernel32;

pub fn initialize(s: *Adapter, _: Allocator, r: Request) Error!void {
    try s.respond(r, .{
        .supportsConfigurationDoneRequest = true,
        .supportsFunctionBreakpoints = true,
        .supportsConditionalBreakpoints = true,
        .supportsHitConditionalBreakpoints = true,
        .supportsLogPoints = true,
        .supportsInstructionBreakpoints = true,
        .supportsTerminateRequest = true,
        .supportTerminateDebuggee = true,
        .supportsSetVariable = true,
        .supportsSetExpression = true,
        .supportsGotoTargetsRequest = true,
        .supportsSteppingGranularity = true,
        .supportsDisassembleRequest = true,
        .supportsReadMemoryRequest = true,
        .supportsWriteMemoryRequest = true,
        .supportsModulesRequest = true,
        .supportsLoadedSourcesRequest = true,
        .supportsEvaluateForHovers = true,
        .supportsVariableType = true,
        .exceptionBreakpointFilters = [_]Filter{.{ .filter = running.throw_filter, .label = "C++ throw" }},
    });
}

const Filter = struct { filter: []const u8, label: []const u8, default: bool = false };

fn makeEngine(s: *Adapter, r: Request) Allocator.Error!?*Engine {
    if (s.engine != null or s.phase != .none) {
        try s.fail(r, "A program is being debugged already.");
        return null;
    }
    const e = try s.gpa.create(Engine);
    errdefer s.gpa.destroy(e);
    e.* = Engine.init(s.gpa) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoDebuggerEngine, error.BadText, error.EngineFailed => {
            s.gpa.destroy(e);
            try s.fail(r, "Windows's Debugger Engine (dbgeng.dll) cannot be loaded.");
            return null;
        },
    };
    s.engine = e;
    return e;
}

/// The symbol folders of the options and of the arguments, in `a`.
fn symbolFolders(s: *Adapter, a: Allocator, r: Request) Allocator.Error!Engine.SymbolFolders {
    var folders: std.ArrayList([]const u8) = .empty;
    try folders.appendSlice(a, s.options.symbols.folders);
    if (types.get(r.arguments, "symbolPath")) |v| switch (v) {
        .string => |t| {
            var it = std.mem.tokenizeScalar(u8, t, ';');
            while (it.next()) |f| try folders.append(a, f);
        },
        .array => |list| for (list.items) |f| if (f == .string) try folders.append(a, f.string),
        else => {},
    };
    return .{ .folders = folders.items, .stores = s.options.symbols.stores, .fetch = s.options.symbols.fetch };
}

fn isThere(a: Allocator, path: []const u8) Error!bool {
    return kernel32.GetFileAttributesW(try wide.from(a, path)) != win32.storage.file_system.INVALID_FILE_ATTRIBUTES;
}

pub fn launch(s: *Adapter, a: Allocator, r: Request) Error!void {
    if (types.optString(r.arguments, "dumpPath")) |path| return openDump(s, a, r, path);
    const program = types.optString(r.arguments, "program") orelse return s.fail(r, "\"program\", the program to debug, is missing.");
    if (!try isThere(a, program)) return s.fail(r, try a.print("There is no program {s}.", .{program}));
    const cwd = types.optString(r.arguments, "cwd");
    if (cwd) |d| if (!try isThere(a, d)) return s.fail(r, try a.print("There is no folder {s}.", .{d}));

    var line: std.ArrayList(u8) = .empty;
    try quote(a, &line, try wide.backslashed(a, program));
    for (types.list(r.arguments, "args") catch &.{}) |v| if (v == .string) {
        try line.append(a, ' ');
        try quote(a, &line, v.string);
    };
    const put = try setEnvironment(a, r);
    defer restoreEnvironment(put);
    const new_console = std.mem.eql(u8, types.optString(r.arguments, "console") orelse "", "new");

    const e = try makeEngine(s, r) orelse return;
    s.program = if (new_console) .{} else Program.open() catch return give(s, r, "No pipe for the program's output can be made.");
    e.launch(try symbolFolders(s, a, r), .{
        .program = program,
        .command_line = line.items,
        .cwd = cwd,
        .new_console = new_console,
        .input = s.program.input,
        .output = s.program.write,
    }) catch |err| return give(s, r, try startFailure(s, a, err));
    s.program.lent();
    try started(s, a, r, std.Io.Dir.path.basename(program), "launch");
}

pub fn attach(s: *Adapter, a: Allocator, r: Request) Error!void {
    const pid = Adapter.intArgument(u32, r, "pid") orelse Adapter.intArgument(u32, r, "processId") orelse return s.fail(r, "\"pid\", the process to attach to, is missing.");
    const e = try makeEngine(s, r) orelse return;
    e.attach(try symbolFolders(s, a, r), pid) catch |err| return give(s, r, try startFailure(s, a, err));
    try started(s, a, r, try a.print("process {d}", .{pid}), "attach");
}

fn openDump(s: *Adapter, a: Allocator, r: Request, path: []const u8) Error!void {
    if (!try isThere(a, path)) return s.fail(r, try a.print("There is no crash dump {s}.", .{path}));
    const e = try makeEngine(s, r) orelse return;
    e.openDump(try symbolFolders(s, a, r), path) catch |err| return give(s, r, try startFailure(s, a, err));
    try started(s, a, r, std.Io.Dir.path.basename(path), "attach");
}

/// The start failed: another can be tried.
fn give(s: *Adapter, r: Request, message: []const u8) Error!void {
    s.closeEngine();
    s.program.close();
    s.program = .{};
    try s.fail(r, message);
}

fn startFailure(s: *Adapter, a: Allocator, err: Engine.StartError) Allocator.Error![]const u8 {
    return switch (err) {
        error.NeverStarted => "It did not get as far as its first instruction.",
        error.OutOfMemory, error.BadText, error.EngineFailed => |x| s.reason(a, x),
    };
}

fn started(s: *Adapter, a: Allocator, r: Request, name: []const u8, how: []const u8) Error!void {
    const e = s.engine orelse return;
    s.phase = .stopped;
    s.stop_on_entry = argumentIs(r, "stopOnEntry");
    e.events.module_loaded = .{ .ctx = s, .call = &moduleLoaded };
    try s.respond(r, null);
    try s.event("process", .{ .name = name, .systemProcessId = e.processId(), .isLocalProcess = true, .startMethod = how, .pointerSize = e.machine.pointerSize() * 8 });
    try running.lookAround(s, a);
    // the client's breakpoints may come
    try s.event("initialized", null);
}

fn argumentIs(r: Request, name: []const u8) bool {
    const v = types.get(r.arguments, name) orelse return false;
    return v == .bool and v.bool;
}

/// Called by the engine as a module comes: the breakpoints in it are to be
/// there before its code runs.
fn moduleLoaded(ctx: *anyopaque) void {
    const s: *Adapter = @ptrCast(@alignCast(ctx));
    const e = s.engine orelse return;
    // one that fails is tried again at the next stop
    e.findSymbols() catch {};
    s.breakpoints.resolve(s) catch {};
}

/// The reason of a kernel dump's stop, which the protocol has none for.
pub const bug_check = "bug check";

pub fn configurationDone(s: *Adapter, a: Allocator, r: Request) Error!void {
    try s.respond(r, null);
    s.configured = true;
    const e = s.engine orelse return;
    if (s.phase != .stopped) return;
    if (e.kernel) {
        const why = if (e.bugCheck()) |b| try b.text(a) else "";
        return running.report(s, a, .{ .reason = bug_check, .description = "Bug check", .text = if (why.len != 0) why else "A kernel dump without a bug check" }, e.state.thread);
    }
    if (e.dump) return running.report(s, a, .{ .reason = "exception", .text = try e.eventText(a) }, e.state.thread);
    if (s.stop_on_entry) {
        if (e.attached or !try s.breakpoints.setEntry(s, a)) return running.report(s, a, .{ .reason = "entry" }, e.state.thread);
    }
    try running.go(s, .go, null);
}

pub fn terminate(s: *Adapter, a: Allocator, r: Request) Error!void {
    try s.respond(r, null);
    if (s.phase == .running) _ = try running.halt(s, a);
    if (s.engine) |e| {
        // a dump, or a process that is to go on, is only let go
        if (e.dump) return running.ended(s, 0);
        e.terminate();
        s.phase = .running;
    }
}

pub fn disconnect(s: *Adapter, a: Allocator, r: Request) Error!void {
    s.done = true;
    const e = s.engine orelse return s.respond(r, null);
    const end = if (types.get(r.arguments, "terminateDebuggee")) |v| v == .bool and v.bool else !e.attached;
    if (s.phase == .running) _ = try running.halt(s, a);
    if (!end and !e.dump) {
        // it goes on without its breakpoints, and past the one it is at
        e.detach();
        e.attached = true;
    } else e.attached = false;
    s.closeEngine();
    s.phase = .ended;
    try s.respond(r, null);
}

/// A variable of this process's own environment, and what it was; null where
/// it was not there.
const Variable = struct { name: [:0]const u16, old: ?[:0]const u16 };

/// Puts the variables of `env` over this process's own, which the program is
/// started with: null takes one away. What they were, in `a`.
fn setEnvironment(a: Allocator, r: Request) Error![]const Variable {
    const v = types.get(r.arguments, "env") orelse return &.{};
    if (v != .object) return &.{};
    const out = try a.alloc(Variable, v.object.count());
    for (out, v.object.keys(), v.object.values()) |*o, key, value| {
        const name = try wide.from(a, key);
        o.* = .{ .name = name, .old = try variableNow(a, name) };
        _ = kernel32.SetEnvironmentVariableW(name, if (value == .string) (try wide.from(a, value.string)).ptr else null);
    }
    return out;
}

fn variableNow(a: Allocator, name: [:0]const u16) Allocator.Error!?[:0]const u16 {
    const size = kernel32.GetEnvironmentVariableW(name, null, 0);
    if (size == 0) return null;
    const buf = try a.allocSentinel(u16, size, 0);
    const n = kernel32.GetEnvironmentVariableW(name, buf.ptr, size);
    return if (n < size) buf[0..n :0] else null;
}

fn restoreEnvironment(list: []const Variable) void {
    for (list) |v| _ = kernel32.SetEnvironmentVariableW(v.name, if (v.old) |o| o.ptr else null);
}

/// `text` as an argument on a command line, as Microsoft's C runtime reads
/// it: in quotes where it must be, the backslashes before a quote doubled.
pub fn quote(a: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    if (text.len != 0 and std.mem.findAny(u8, text, " \t\n\x0b\"") == null) return out.appendSlice(a, text);
    try out.append(a, '"');
    var slashes: usize = 0;
    for (text) |c| {
        switch (c) {
            '\\' => slashes += 1,
            '"' => {
                try out.appendNTimes(a, '\\', slashes + 1);
                slashes = 0;
            },
            else => slashes = 0,
        }
        try out.append(a, c);
    }
    try out.appendNTimes(a, '\\', slashes);
    try out.append(a, '"');
}
