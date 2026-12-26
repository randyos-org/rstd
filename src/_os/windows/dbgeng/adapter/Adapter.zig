//! A debug adapter in front of Windows's Debugger Engine: one session of
//! the Debug Adapter Protocol over two handles, usually the process's
//! standard input and output. The engine wants every call on one thread,
//! which is `serve`'s: it waits for the program a little at a time, and
//! between waits answers the client.
//!
//! `launch` takes `program`, `args`, `cwd`, `env`, `stopOnEntry`,
//! `symbolPath` (folders), `console` (`new` for a console window of its
//! own) and `dumpPath` (a crash dump to open instead); `attach` takes
//! `pid`, `stopOnEntry` and `symbolPath`.

const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const Server = @import("../../../../dap/Server.zig");
const types = @import("../../../../dap/types.zig");
const Engine = @import("../Engine.zig");
const Language = @import("../Language.zig");
const Breakpoints = @import("Breakpoints.zig");
const Link = @import("Link.zig");
const Program = @import("Program.zig");
const begin = @import("begin.zig");
const inspect = @import("inspect.zig");
const running = @import("running.zig");

const Allocator = std.mem.Allocator;

/// The reason of a kernel dump's stop.
pub const bug_check = begin.bug_check;

const HANDLE = win32.foundation.HANDLE;
const Request = Server.Request;
const Adapter = @This();

pub const Options = struct {
    /// Its name in what it tells the user.
    name: []const u8 = "dbgeng",
    language: Language,
    symbols: Engine.SymbolFolders = .{},
};

/// The state of what is debugged.
pub const Phase = enum { none, stopped, running, ended };

gpa: Allocator,
options: Options,
link: Link,
server: Server = .{},
engine: ?*Engine = null,
phase: Phase = .none,
/// `configurationDone` came: the program may go on.
configured: bool = false,
stop_on_entry: bool = false,
breakpoints: Breakpoints,
program: Program = .{},
/// The threads at the last stop, told of while the program runs.
threads: std.heap.ArenaAllocator,
thread_list: []const Thread = &.{},
/// The modules told of, by base.
modules: std.ArrayList(struct { base: u64, symbols: @FieldType(Engine.Module, "symbols") }) = .empty,
/// What the last `gotoTargets` offered.
targets: std.ArrayList(u64) = .empty,
done: bool = false,

pub const Thread = struct { id: u32, name: []const u8 };

pub const Error = Engine.Error;

/// How long the program is waited for before the client is looked at, and
/// how long the client while nothing runs, in milliseconds.
const engine_wait = 20;
const client_wait = 1000;

/// Speaks with the client over `input` and `output` until it disconnects or
/// is gone. `gpa` is used on two threads. What is debugged is ended, or
/// where attached to let go.
pub fn serve(gpa: Allocator, io: std.Io, input: HANDLE, output: HANDLE, options: Options) Link.Error!void {
    var s: Adapter = .{ .gpa = gpa, .options = options, .link = undefined, .breakpoints = .{ .gpa = gpa }, .threads = .init(gpa) };
    try s.link.init(gpa, io, input, output);
    defer s.deinit();
    while (!s.done) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        switch (s.link.next(if (s.phase == .running) 0 else client_wait)) {
            .none => {},
            .ended => return,
            .body => |body| {
                defer gpa.free(body);
                const r = try Server.read(a, body) orelse continue;
                try s.answer(a, r);
                continue;
            },
        }
        if (s.phase == .running) running.wait(&s, a, engine_wait) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadText, error.EngineFailed => try s.say(a, "The program could not be waited for", err),
        };
    }
}

fn deinit(s: *Adapter) void {
    s.closeEngine();
    s.link.deinit();
    s.program.close();
    s.breakpoints.deinit();
    s.threads.deinit();
    s.modules.deinit(s.gpa);
    s.targets.deinit(s.gpa);
}

/// Ends the program, or lets it go.
pub fn closeEngine(s: *Adapter) void {
    const e = s.engine orelse return;
    s.engine = null;
    e.deinit();
    s.gpa.destroy(e);
}

const Handler = *const fn (*Adapter, Allocator, Request) Error!void;

/// What a request needs of the program.
const Needs = enum { nothing, engine, stopped };

const Entry = struct { needs: Needs, call: Handler };

const requests: std.StaticStringMap(Entry) = .initComptime(.{
    .{ "initialize", Entry{ .needs = .nothing, .call = &begin.initialize } },
    .{ "launch", Entry{ .needs = .nothing, .call = &begin.launch } },
    .{ "attach", Entry{ .needs = .nothing, .call = &begin.attach } },
    .{ "configurationDone", Entry{ .needs = .nothing, .call = &begin.configurationDone } },
    .{ "disconnect", Entry{ .needs = .nothing, .call = &begin.disconnect } },
    .{ "terminate", Entry{ .needs = .engine, .call = &begin.terminate } },
    .{ "setBreakpoints", Entry{ .needs = .engine, .call = &Breakpoints.setSource } },
    .{ "setFunctionBreakpoints", Entry{ .needs = .engine, .call = &Breakpoints.setFunctions } },
    .{ "setInstructionBreakpoints", Entry{ .needs = .engine, .call = &Breakpoints.setInstructions } },
    .{ "setExceptionBreakpoints", Entry{ .needs = .engine, .call = &running.setExceptions } },
    .{ "continue", Entry{ .needs = .stopped, .call = &running.@"continue" } },
    .{ "next", Entry{ .needs = .stopped, .call = &running.next } },
    .{ "stepIn", Entry{ .needs = .stopped, .call = &running.stepIn } },
    .{ "stepOut", Entry{ .needs = .stopped, .call = &running.stepOut } },
    .{ "pause", Entry{ .needs = .engine, .call = &running.pause } },
    .{ "gotoTargets", Entry{ .needs = .stopped, .call = &running.gotoTargets } },
    .{ "goto", Entry{ .needs = .stopped, .call = &running.goto } },
    .{ "threads", Entry{ .needs = .engine, .call = &inspect.threads } },
    .{ "stackTrace", Entry{ .needs = .stopped, .call = &inspect.stackTrace } },
    .{ "scopes", Entry{ .needs = .stopped, .call = &inspect.scopes } },
    .{ "variables", Entry{ .needs = .stopped, .call = &inspect.variables } },
    .{ "evaluate", Entry{ .needs = .stopped, .call = &inspect.evaluate } },
    .{ "setVariable", Entry{ .needs = .stopped, .call = &inspect.setVariable } },
    .{ "setExpression", Entry{ .needs = .stopped, .call = &inspect.setExpression } },
    .{ "disassemble", Entry{ .needs = .stopped, .call = &inspect.disassemble } },
    .{ "readMemory", Entry{ .needs = .stopped, .call = &inspect.readMemory } },
    .{ "writeMemory", Entry{ .needs = .stopped, .call = &inspect.writeMemory } },
    .{ "modules", Entry{ .needs = .stopped, .call = &inspect.modules } },
    .{ "loadedSources", Entry{ .needs = .stopped, .call = &inspect.loadedSources } },
});

fn answer(s: *Adapter, a: Allocator, r: Request) Allocator.Error!void {
    const entry = requests.get(r.command) orelse return s.fail(r, try a.print("The request \"{s}\" is not known.", .{r.command}));
    switch (entry.needs) {
        .nothing => {},
        .engine, .stopped => if (s.engine == null or s.phase == .ended) return s.fail(r, "No program is being debugged."),
    }
    if (entry.needs == .stopped and s.phase != .stopped) return s.fail(r, "The program is running.");
    entry.call(s, a, r) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.BadText, error.EngineFailed => s.fail(r, try s.reason(a, err)),
    };
}

/// Why `err`, for the user to read.
pub fn reason(s: *Adapter, a: Allocator, err: Error) Allocator.Error![]const u8 {
    switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadText => return "The text is not valid UTF-8.",
        error.EngineFailed => {},
    }
    const code = if (s.engine) |e| e.failure else 0;
    return failureText(a, code);
}

/// An `HRESULT` in Windows's words, and its number.
pub fn failureText(a: Allocator, code: u32) Allocator.Error![]const u8 {
    var buf: [512:0]u16 = undefined;
    const n = win32.kernel32.FormatMessageW(.{ .FROM_SYSTEM = 1, .IGNORE_INSERTS = 1 }, null, code, 0, @ptrCast(&buf), buf.len, null);
    if (n == 0) return a.print("The Debugger Engine failed (0x{x:0>8}).", .{code});
    const text = try a.print("{f}", .{std.unicode.fmtUtf16Le(buf[0..n])});
    return a.print("{s} (0x{x:0>8})", .{ std.mem.trimEnd(u8, text, "\r\n ."), code });
}

pub fn respond(s: *Adapter, r: Request, body: anytype) Allocator.Error!void {
    const text = try s.server.respond(s.gpa, r, body);
    defer s.gpa.free(text);
    try s.link.send(text);
}

pub fn fail(s: *Adapter, r: Request, message: []const u8) Allocator.Error!void {
    const text = try s.server.fail(s.gpa, r, message);
    defer s.gpa.free(text);
    try s.link.send(text);
}

pub fn event(s: *Adapter, name: []const u8, body: anytype) Allocator.Error!void {
    const text = try s.server.event(s.gpa, name, body);
    defer s.gpa.free(text);
    try s.link.send(text);
}

pub fn tell(s: *Adapter, a: Allocator, category: []const u8, text: []const u8) Allocator.Error!void {
    if (text.len == 0) return;
    try s.event("output", .{ .category = category, .output = try Server.validText(a, text) });
}

/// Tells the user of a failure no request asked for.
pub fn say(s: *Adapter, a: Allocator, what: []const u8, err: Error) Allocator.Error!void {
    try s.tell(a, "important", try a.print("{s}: {s}\n", .{ what, try s.reason(a, err) }));
}

/// The integer argument `name`, as a `T`.
pub fn intArgument(comptime T: type, r: Request, name: []const u8) ?T {
    return std.math.cast(T, types.optInt(r.arguments, name) orelse return null);
}

test {
    if (sysinfo.target.cpu.arch == .x86_64) _ = @import("../_test/adapter.zig");
    if (sysinfo.target.cpu.arch == .x86_64) _ = @import("../_test/begin.zig");
    if (sysinfo.target.cpu.arch == .x86_64) _ = @import("../_test/kernel_adapter.zig");
    _ = Program;
}
