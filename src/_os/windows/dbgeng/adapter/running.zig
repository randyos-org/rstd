//! Going on, stepping and stopping: the requests, the engine's stops told
//! as events, and what is looked at anew at each.

const std = @import("std");
const win32 = @import("win32");
const Server = @import("../../../../dap/Server.zig");
const types = @import("../../../../dap/types.zig");
const Adapter = @import("Adapter.zig");
const Engine = @import("../Engine.zig");
const wide = @import("../wide.zig");

const Allocator = std.mem.Allocator;
const Error = Adapter.Error;
const Request = Server.Request;
const kernel32 = win32.kernel32;

pub const throw_filter = "cpp_throw";

const no_run = "A crash dump does not run.";

/// Lets the program go on; nothing read of it holds any longer.
pub fn go(s: *Adapter, how: Engine.Resume, thread: ?u32) Error!void {
    const e = s.engine orelse return;
    try e.go(how, thread);
    s.options.language.resumed();
    s.phase = .running;
}

fn resumes(s: *Adapter, r: Request, how: Engine.Resume) Error!void {
    const e = s.engine orelse return;
    if (e.dump) return s.fail(r, no_run);
    const thread = if (Adapter.intArgument(u32, r, "threadId")) |id| e.threadOf(id) else null;
    try go(s, how, thread);
    if (how == .go) try s.respond(r, .{ .allThreadsContinued = true }) else try s.respond(r, null);
}

fn unitOf(r: Request) Engine.Unit {
    return if (std.mem.eql(u8, types.optString(r.arguments, "granularity") orelse "", "instruction")) .instruction else .line;
}

pub fn @"continue"(s: *Adapter, _: Allocator, r: Request) Error!void {
    try resumes(s, r, .go);
}

pub fn next(s: *Adapter, _: Allocator, r: Request) Error!void {
    try resumes(s, r, .{ .over = unitOf(r) });
}

pub fn stepIn(s: *Adapter, _: Allocator, r: Request) Error!void {
    try resumes(s, r, .{ .into = unitOf(r) });
}

pub fn stepOut(s: *Adapter, _: Allocator, r: Request) Error!void {
    try resumes(s, r, .out);
}

pub fn pause(s: *Adapter, _: Allocator, r: Request) Error!void {
    if (s.engine) |e| e.interrupt();
    try s.respond(r, null);
}

pub fn setExceptions(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    var on = false;
    for (types.list(r.arguments, "filters") catch &.{}) |f| on = on or (f == .string and std.mem.eql(u8, f.string, throw_filter));
    if (!e.dump) {
        const halted = try halt(s, a);
        e.breakOnThrow(on);
        try s.respond(r, null);
        return unhalt(s, a, halted);
    }
    try s.respond(r, null);
}

/// The places of a line the stopped thread can go on from: only in its own
/// function, whose stack and registers another would not find.
pub fn gotoTargets(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    const Target = struct { id: u32, label: []const u8, line: u32, instructionPointerReference: []const u8 };
    const source = types.source(r.arguments) orelse return s.fail(r, "The source is missing.");
    const line = Adapter.intArgument(u32, r, "line") orelse return s.fail(r, "The line is missing.");
    s.targets.clearRetainingCapacity();
    const at = try e.lineAddress(a, source.path, line) orelse return s.respond(r, .{ .targets = &[_]Target{} });
    const frames = try e.stack(e.state.thread);
    const there = try e.symbolAt(a, at.address);
    const inside = if (there) |f| frames.len != 0 and at.address - f.displacement == frames[0].instruction - frames[0].displacement else false;
    if (!inside) return s.respond(r, .{ .targets = &[_]Target{} });
    try s.targets.append(s.gpa, at.address);
    try s.respond(r, .{ .targets = &[_]Target{.{ .id = 1, .label = try a.print("line {d}", .{at.line}), .line = at.line, .instructionPointerReference = try a.print("0x{x}", .{at.address}) }} });
}

pub fn goto(s: *Adapter, a: Allocator, r: Request) Error!void {
    const e = s.engine orelse return;
    if (e.dump) return s.fail(r, no_run);
    const id = Adapter.intArgument(u32, r, "targetId") orelse 0;
    if (id == 0 or id > s.targets.items.len) return s.fail(r, "The place is no longer known.");
    const thread = (if (Adapter.intArgument(u32, r, "threadId")) |t| e.threadOf(t) else null) orelse e.state.thread;
    try e.setInstruction(thread, s.targets.items[id - 1]);
    s.options.language.resumed();
    try s.respond(r, null);
    try report(s, a, .{ .reason = "goto" }, thread);
}

/// How a program that was to be stopped for a request came to stop.
pub const Halted = union(enum) {
    /// It was stopped, or does not stop.
    no,
    /// It was broken into, for the request alone.
    yes,
    /// It stopped by itself meanwhile.
    itself: Engine.Stop,
};

/// How long the program may take to stop, in milliseconds.
const halt_limit = 5000;

/// Stops the program for a request, without telling the client.
pub fn halt(s: *Adapter, a: Allocator) Error!Halted {
    const e = s.engine orelse return .no;
    if (s.phase != .running) return .no;
    e.interrupt();
    var waited: u32 = 0;
    while (waited < halt_limit) : (waited += 100) {
        const stop = try e.wait(a, 100);
        switch (stop) {
            .running => continue,
            .pause => {
                s.phase = .stopped;
                return .yes;
            },
            .breakpoint, .step, .exception, .trap, .exited => {
                s.phase = if (stop == .exited) .ended else .stopped;
                return .{ .itself = stop };
            },
        }
    }
    return .no;
}

/// Has the program go on as before `halt`.
pub fn unhalt(s: *Adapter, a: Allocator, halted: Halted) Error!void {
    const e = s.engine orelse return;
    switch (halted) {
        .no => {},
        // where a step was to end is lost with it
        .yes => if (e.state.how == .go) try go(s, .go, null) else try report(s, a, .{ .reason = "pause", .description = "The step was cut short to change the breakpoints" }, e.state.thread),
        .itself => |stop| try handle(s, a, stop),
    }
}

/// Waits `ms` for the program, and tells of what it wrote and of its stop.
pub fn wait(s: *Adapter, a: Allocator, ms: u32) Error!void {
    const e = s.engine orelse return;
    const stop = try e.wait(a, ms);
    try said(s, a);
    try handle(s, a, stop);
}

fn said(s: *Adapter, a: Allocator) Error!void {
    const e = s.engine orelse return;
    try s.tell(a, "stdout", try s.program.take(a));
    try s.tell(a, "console", try e.output.take(a));
}

fn handle(s: *Adapter, a: Allocator, stop: Engine.Stop) Error!void {
    const e = s.engine orelse return;
    switch (stop) {
        .running => {},
        .breakpoint => |b| {
            s.phase = .stopped;
            if (s.breakpoints.isEntry(b.id)) return report(s, a, .{ .reason = "entry" }, b.thread);
            const frames = try e.stack(b.thread);
            const address = if (frames.len == 0) 0 else frames[0].instruction;
            const stopping = try s.breakpoints.hitAt(s, a, .{ .thread = b.thread, .index = 0 }, address) orelse {
                try e.goOn();
                s.options.language.resumed();
                s.phase = .running;
                return;
            };
            try report(s, a, .{ .reason = "breakpoint", .hits = stopping }, b.thread);
        },
        .step => |t| try report(s, a, .{ .reason = "step" }, t),
        .pause => |t| try report(s, a, .{ .reason = "pause" }, t),
        .trap => |t| try report(s, a, .{ .reason = "exception", .description = "Break instruction", .text = "The program ran a break instruction of its own (code 80000003)" }, t),
        .exception => |x| try report(s, a, .{ .reason = "exception", .description = x.description, .text = try a.print("{s} at 0x{x}", .{ x.description, x.address }) }, x.thread),
        .exited => |code| {
            try said(s, a);
            try ended(s, code);
        },
    }
}

pub fn ended(s: *Adapter, code: u32) Error!void {
    s.phase = .ended;
    s.options.language.resumed();
    try s.event("exited", .{ .exitCode = code });
    try s.event("terminated", null);
}

pub const Reason = struct {
    reason: []const u8,
    description: ?[]const u8 = null,
    text: ?[]const u8 = null,
    hits: ?[]const u32 = null,
};

/// Tells the client that the program stopped, `thread` with it.
pub fn report(s: *Adapter, a: Allocator, why: Reason, thread: u32) Error!void {
    const e = s.engine orelse return;
    s.phase = .stopped;
    s.targets.clearRetainingCapacity();
    try lookAround(s, a);
    var system_id: ?u32 = null;
    for (try e.threads(a)) |t| if (t.id == thread) {
        system_id = t.system_id;
    };
    try s.event("stopped", .{
        .reason = why.reason,
        .description = why.description,
        .text = why.text,
        .threadId = system_id,
        .allThreadsStopped = true,
        .hitBreakpointIds = why.hits,
    });
}

/// The threads and the modules of a program that has stopped, and what
/// waited for a module.
pub fn lookAround(s: *Adapter, a: Allocator) Error!void {
    const e = s.engine orelse return;
    try readThreads(s, e);
    try e.findSymbols();
    try s.breakpoints.resolve(s);
    const list = try e.modules(a);
    for (list) |m| {
        const known = for (s.modules.items) |*k| {
            if (k.base == m.base) break k;
        } else null;
        if (known) |k| {
            // the engine reads most symbols once they are needed
            if (k.symbols == m.symbols) continue;
            k.symbols = m.symbols;
        } else try s.modules.append(s.gpa, .{ .base = m.base, .symbols = m.symbols });
        try s.event("module", .{ .reason = if (known == null) "new" else "changed", .module = try moduleOf(a, m) });
    }
    var i: usize = 0;
    while (i < s.modules.items.len) {
        const base = s.modules.items[i].base;
        const there = for (list) |m| {
            if (m.base == base) break true;
        } else false;
        if (there) {
            i += 1;
            continue;
        }
        _ = s.modules.orderedRemove(i);
        try s.event("module", .{ .reason = "removed", .module = .{ .id = try a.print("0x{x}", .{base}), .name = "" } });
    }
}

pub const Told = struct {
    id: []const u8,
    name: []const u8,
    path: ?[]const u8,
    symbolStatus: []const u8,
    symbolFilePath: ?[]const u8,
    addressRange: []const u8,
};

pub fn moduleOf(a: Allocator, m: Engine.Module) Allocator.Error!Told {
    const path: ?[]const u8 = if (m.path.len == 0) null else m.path;
    return .{
        .id = try a.print("0x{x}", .{m.base}),
        .name = if (path) |p| std.Io.Dir.path.basename(p) else m.name,
        .path = path,
        .symbolStatus = switch (m.symbols) {
            .none => "No symbols",
            .not_loaded => "Deferred",
            .exports => "No symbols, exports only",
            .loaded => "Symbols loaded",
        },
        .symbolFilePath = if (m.symbol_file.len == 0) null else m.symbol_file,
        .addressRange = try a.print("0x{x}-0x{x}", .{ m.base, m.base + m.size }),
    };
}

fn readThreads(s: *Adapter, e: *Engine) Error!void {
    s.thread_list = &.{};
    _ = s.threads.reset(.retain_capacity);
    const a = s.threads.allocator();
    const list = try e.threads(a);
    const out = try a.alloc(Adapter.Thread, list.len);
    for (list, out) |t, *o| o.* = .{
        .id = t.system_id,
        // a dump's are not this machine's
        .name = if (e.kernel) try a.print("Processor {d}", .{t.id}) else if (e.dump) try a.print("Thread {d}", .{t.system_id}) else try threadName(a, t.system_id),
    };
    s.thread_list = out;
}

/// The name the program gave the thread `id`, else its ID.
fn threadName(a: Allocator, id: u32) Allocator.Error![]const u8 {
    if (kernel32.OpenThread(.{ .QUERY_LIMITED_INFORMATION = 1 }, 0, id)) |h| {
        defer _ = kernel32.CloseHandle(h);
        var name: ?[*:0]u16 = null;
        if (Engine.ok(kernel32.GetThreadDescription(h, @ptrCast(&name)))) if (name) |n| {
            defer _ = kernel32.LocalFree(@bitCast(@intFromPtr(n)));
            const text = std.mem.span(n);
            if (text.len != 0) return wide.to(a, text);
        };
    }
    return a.print("Thread {d}", .{id});
}
