//! A client of the adapter's for its tests: the adapter serves on a thread
//! over two pipes, and `ask` and `until` go through its messages, each
//! waited for ten seconds at most.

const std = @import("std");
const win32 = @import("win32");
const dap = @import("../../../../dap/__root__.zig");
const Adapter = @import("../adapter/Adapter.zig");
const Engine = @import("../Engine.zig");
const C = @import("../c/C.zig");
const harness = @import("harness.zig");

const Allocator = std.mem.Allocator;
const testing = std.testing;
const kernel32 = win32.kernel32;
const Session = @This();

arena: std.heap.ArenaAllocator,
client: dap.Client,
reader: dap.base.Reader = .{},
to: harness.Pipe,
from: harness.Pipe,
thread: std.Thread,
/// The events that came while something else was waited for.
events: std.ArrayList(dap.events.Event) = .empty,
/// What the program wrote.
output: std.ArrayList(u8) = .empty,

pub fn start(s: *Session, symbols: Engine.SymbolFolders) !void {
    var to: harness.Pipe = try .open();
    errdefer to.close();
    var from: harness.Pipe = try .open();
    errdefer from.close();
    s.* = .{
        .arena = .init(testing.allocator),
        .client = .init(testing.allocator),
        .to = to,
        .from = from,
        .thread = try std.Thread.spawn(.{}, serve, .{ to.read orelse return error.NoPipe, from.write orelse return error.NoPipe, symbols }),
    };
    _ = try s.ask(s.client.initialize(testing.allocator, .{ .client_id = "test", .client_name = "test", .adapter_id = "dbgeng" }));
}

fn serve(input: win32.foundation.HANDLE, output: win32.foundation.HANDLE, symbols: Engine.SymbolFolders) void {
    var c: C = .init(testing.allocator);
    defer c.deinit();
    Adapter.serve(testing.allocator, testing.io, input, output, .{ .language = c.language(), .symbols = symbols }) catch |err| std.debug.print("the adapter: {t}\n", .{err});
}

/// Ends the session, the program with it unless `keep`.
pub fn end(s: *Session, keep: bool) void {
    if (s.client.disconnect(testing.allocator, !keep)) |body| {
        _ = s.ask(body) catch |err| std.debug.print("disconnect: {t}\n", .{err});
    } else |_| {}
    if (s.to.write) |h| _ = kernel32.CloseHandle(h);
    s.to.write = null;
    s.thread.join();
    s.to.close();
    s.from.close();
    s.reader.deinit(testing.allocator);
    s.client.deinit();
    s.arena.deinit();
}

fn next(s: *Session) !dap.Client.Event {
    const a = s.arena.allocator();
    for (0..1000) |_| {
        if (try s.reader.next()) |body| {
            const ev = try s.client.handle(a, try a.dupe(u8, body));
            if (ev == .event and ev.event == .output) try s.output.appendSlice(a, ev.event.output.output);
            return ev;
        }
        const bytes = try s.from.take(a);
        if (bytes.len == 0) kernel32.Sleep(10) else try s.reader.feed(testing.allocator, bytes);
    }
    return error.NoAnswer;
}

fn send(s: *Session, body: Allocator.Error![]u8) !void {
    const b = try body;
    defer testing.allocator.free(b);
    const text = try dap.base.frame(testing.allocator, b);
    defer testing.allocator.free(text);
    var put: u32 = 0;
    if (kernel32.WriteFile(s.to.write, text.ptr, @intCast(text.len), &put, null) == 0) return error.NoPipe;
}

/// The answer to the request `body`.
pub fn ask(s: *Session, body: Allocator.Error![]u8) !dap.Client.Result {
    try s.send(body);
    while (true) switch (try s.next()) {
        .answered => |r| return r.result,
        .failed => |f| {
            std.debug.print("{t} failed: {s}\n", .{ f.asked, f.message });
            return error.Failed;
        },
        .event => |e| try s.events.append(s.arena.allocator(), e),
        .none, .reply => {},
    };
}

/// Why the request `body` fails.
pub fn refused(s: *Session, body: Allocator.Error![]u8) ![]const u8 {
    try s.send(body);
    while (true) switch (try s.next()) {
        .answered => return error.NotRefused,
        .failed => |f| return f.message,
        .event => |e| try s.events.append(s.arena.allocator(), e),
        .none, .reply => {},
    };
}

/// The next event of `kind`, those before it passed over.
pub fn until(s: *Session, comptime kind: std.meta.Tag(dap.events.Event)) !@FieldType(dap.events.Event, @tagName(kind)) {
    while (s.events.items.len != 0) {
        const e = s.events.orderedRemove(0);
        if (e == kind) return @field(e, @tagName(kind));
    }
    while (true) switch (try s.next()) {
        .event => |e| if (e == kind) return @field(e, @tagName(kind)),
        .answered, .failed, .none, .reply => {},
    };
}

/// Starts the program in the mode `args[0]`, its breakpoints set and the
/// program running.
pub fn launch(s: *Session, bits: harness.Bits, args: []const []const u8, extra: struct { stopOnEntry: bool = false }, path: []const u8, bps: []const dap.Client.SourceBreakpoint) ![]const dap.types.Breakpoint {
    const a = s.arena.allocator();
    const program = try harness.program(a, bits);
    _ = try s.ask(s.client.launch(testing.allocator, .{ .program = program, .args = args, .stopOnEntry = extra.stopOnEntry, .env = .{ .DBGENG_TEST = "a variable" } }));
    try s.until(.initialized);
    const set = try s.ask(s.client.setBreakpoints(testing.allocator, path, bps));
    _ = try s.ask(s.client.configurationDone(testing.allocator));
    return set.breakpoints;
}

pub fn frames(s: *Session, thread: i64) ![]const dap.types.StackFrame {
    return (try s.ask(s.client.stackTrace(testing.allocator, thread, 0, 0))).stack.frames;
}

pub fn value(s: *Session, frame: ?i64, text: []const u8) ![]const u8 {
    return (try s.ask(s.client.evaluate(testing.allocator, text, frame, .watch))).evaluated.result;
}
