//! A console's server on a thread of this process, in the place of Windows'
//! `conhost.exe`: it answers the programs attached to a console of the
//! driver's (`Driver`) and writes what they write into an `rstd.vt` screen.
//! No host process and no pipes; no window.
//!
//! Not all calls are answered yet (chasingdaylight/riptide#572 has the steps
//! to come).
const std = @import("std");
const Screen = @import("../../../vt/Screen.zig");
const conpty = @import("../conpty.zig");
const Job = @import("../job.zig").Job;
const Shared = @import("../../../pty/Shared.zig");
const Driver = @import("Driver.zig");
const Console = @import("Console.zig");
const Wanted = @import("object.zig").Wanted;
const Reading = @import("../../../pty/__root__.zig").Reading;
const Request = @import("Request.zig");
const Utf16 = @import("Utf16.zig");
const answers = @import("answers.zig");
const bodies = @import("bodies.zig");
const calls = @import("calls.zig");
const codepage = @import("codepage.zig");
const ctrl = @import("ctrl.zig");
const handles = @import("handles.zig");
const messages = @import("messages.zig");
const record = @import("record.zig");
const Decoder = @import("Decoder.zig");
const Input = @import("Input.zig");
const Line = @import("Line.zig");

const Server = @This();
const Allocator = std.mem.Allocator;

gpa: Allocator,
io: std.Io,
driver: Driver,
/// What `spawn` hands Windows as the pseudo console.
handle: messages.PseudoConsole,
/// Used with `lock` held, as the screen in it is.
console: Console,
lock: *std.Io.Mutex,
changed: ?*Shared.Changed,
/// The screen's version when `changed` was last told.
seen: u64,
thread: ?std.Thread = null,
/// Half a character between two writes, of each kind of text.
utf16: Utf16 = .{},
decoder: codepage.Decoder = .{},
/// What the terminal sends, on its way to records.
keys: Decoder = .{},
/// The calls that wait, in the order they came: reads for input, writes for
/// the output to go on.
waits: std.ArrayList(*Request) = .empty,
/// Whether a read ever waited here.
read_waited: bool = false,
/// Whether programs were told that there is input.
ready: bool = false,
/// Where the next message goes while the last one waits.
spare: ?*Request = null,

/// Told of every message as it is answered, on a server's thread or one that
/// calls `input`, `resize` or `hangUp`, with the lock held or not: for tools
/// that look at what programs ask (`tools/pty-run.zig`). Set before the first
/// server is made.
pub var trace: ?*const fn (request: *const Request, status: messages.Status) void = null;

/// A console with no programs yet, served from here on, which writes into the
/// screen of `shared` until `destroy`.
pub fn create(gpa: Allocator, shared: Shared) (Allocator.Error || error{CannotCreate})!*Server {
    const self = try gpa.create(Server);
    errdefer gpa.destroy(self);
    var driver = try Driver.open();
    errdefer driver.close();
    const io = shared.io;
    shared.lock.lockUncancelable(io);
    defer shared.lock.unlock(io);
    self.* = .{ .gpa = gpa, .io = io, .driver = driver, .handle = .{ .reference = driver.reference }, .console = .init(gpa, shared.screen), .lock = shared.lock, .changed = shared.changed, .seen = shared.screen.version };
    self.thread = std.Thread.spawn(.{}, serve, .{self}) catch return error.CannotCreate;
    return self;
}

/// Starts `command_line` in the console, as `conpty.startIn` does. Not
/// after `release`.
pub fn spawn(self: *Server, gpa: Allocator, command_line: []const u8, cwd: ?[]const u8, job: ?Job, env: ?[:0]const u16) conpty.SpawnError!conpty.Process {
    return conpty.startIn(@ptrCast(&self.handle), gpa, command_line, cwd, job, env);
}

/// No program is started here any more: the server ends with the last one
/// attached (`join`).
pub fn release(self: *Server) void {
    self.driver.release();
    self.handle.reference = null;
}

/// Waits for the server's end, after `release`.
pub fn join(self: *Server) void {
    if (self.thread) |t| t.join();
    self.thread = null;
}

/// Ends the server, programs attached or not, and frees it. One that still
/// runs has no console after it: its console functions fail. It does not
/// end by this alone; `job` ends it.
pub fn destroy(self: *Server) void {
    self.driver.stop();
    self.join();
    self.driver.close();
    for (self.waits.items) |request| self.free(request);
    self.waits.deinit(self.gpa);
    self.keys.deinit(self.gpa);
    self.console.deinit(self.gpa);
    self.gpa.destroy(self);
}

/// Sends every program attached `event`; from any thread. How many Windows
/// took it for.
pub fn signal(self: *Server, event: ctrl.Event) usize {
    self.lock.lockUncancelable(self.io);
    var sending: Sending = .init(self, event, 0, null);
    self.lock.unlock(self.io);
    return sending.send(self.gpa);
}

/// What the terminal sends for keys, pasted text and the mouse (UTF-8,
/// whole characters and sequences), without `lock` held; from any thread.
pub fn input(self: *Server, bytes: []const u8) Allocator.Error!void {
    self.lock.lockUncancelable(self.io);
    defer self.leave();
    var rest = bytes;
    // what was typed before Ctrl+C belongs to the read that it ends
    while (std.mem.findScalar(u8, rest, 3)) |i| {
        if (i != 0) try self.keys.feed(&self.console.input, rest[0..i]);
        self.settle();
        try self.keys.feed(&self.console.input, rest[i..][0..1]);
        self.settle();
        rest = rest[i + 1 ..];
    }
    if (rest.len != 0) try self.keys.feed(&self.console.input, rest);
}

/// Whether a program's read waits for input, without `lock` held; from any
/// thread.
pub fn reading(self: *Server) Reading {
    self.lock.lockUncancelable(self.io);
    defer self.lock.unlock(self.io);
    for (self.waits.items) |request| if (request.call != .write) return .now;
    return if (self.read_waited) .before else .never;
}

/// Gives the screen another size and tells the programs, without `lock`
/// held; from any thread. A line that is typed is drawn again.
pub fn resize(self: *Server, columns: u16, rows: u16) Allocator.Error!void {
    self.lock.lockUncancelable(self.io);
    defer self.leave();
    const screen = self.console.screen;
    if (columns == screen.columns and rows == screen.rows) return;
    const in = &self.console.input;
    for (self.waits.items) |request| if (request.line) |line| line.beforeResize(self.screenOf(line));
    // what cannot be laid out again is as it was
    defer for (self.waits.items) |request| if (request.line) |line| line.afterResize(self.gpa, in, self.screenOf(line)) catch {};
    try screen.resize(columns, rows);
    try self.console.buffers.resize(columns, rows);
    const size = self.console.size();
    if (in.modes.window) _ = try in.write(&.{record.size(size.X, size.Y)});
}

fn screenOf(self: *Server, line: *const Line) *Screen {
    return self.console.buffers.of(line.buffer).screen;
}

/// Lets go of `lock` after a change: what it means for the calls that wait
/// and for the programs is done first.
fn leave(self: *Server) void {
    self.settle();
    var sending: [3]Sending = undefined;
    var n: usize = 0;
    const events = self.console.input.events;
    self.console.input.events = .{};
    if (events.c) {
        sending[n] = .init(self, .c, 0, null);
        n += 1;
    }
    if (events.@"break") {
        sending[n] = .init(self, .@"break", 0, null);
        n += 1;
    }
    if (self.console.generated) |g| {
        sending[n] = .init(self, g.event, g.group, g.process);
        n += 1;
    }
    self.console.generated = null;
    const version = self.console.screen.version;
    const changed = version != self.seen;
    self.seen = version;
    self.letGo();
    if (changed) self.tell();
    for (sending[0..n]) |*s| _ = s.send(self.gpa);
}

/// Unlocks `lock` and lets a thread that waits for it have it: a program that
/// writes without a pause would otherwise take it again each time before the
/// view or a typed Ctrl+C is awake.
fn letGo(self: *Server) void {
    const awaited = self.lock.state.load(.monotonic) == .contended;
    self.lock.unlock(self.io);
    if (!awaited) return;
    const from = std.Io.Clock.awake.now(self.io);
    while (self.lock.state.load(.monotonic) == .unlocked) {
        if (from.durationTo(std.Io.Clock.awake.now(self.io)).toMicroseconds() > 1000) return;
        std.Thread.yield() catch {};
    }
}

/// An event and who gets it, sent without `lock` held: Windows may wait for
/// a program that needs this server meanwhile.
const Sending = struct {
    event: ctrl.Event,
    ids: []u32,

    fn init(self: *Server, event: ctrl.Event, group: u32, other: ?u32) Sending {
        const clients = &self.console.clients;
        // with no memory it is lost
        const ids = self.gpa.alloc(u32, clients.list.items.len + 1) catch return .{ .event = event, .ids = &.{} };
        @memset(ids[clients.ids(group, ids)..], 0);
        ids[ids.len - 1] = other orelse 0;
        return .{ .event = event, .ids = ids };
    }

    /// How many Windows took it for.
    fn send(self: *Sending, gpa: Allocator) usize {
        defer gpa.free(self.ids);
        var n: usize = 0;
        for (self.ids) |id| {
            if (id != 0 and ctrl.send(id, self.event)) n += 1;
        }
        return n;
    }
};

fn settle(self: *Server) void {
    const in = &self.console.input;
    if (in.events.@"break") self.end(.reads_of_text);
    if (in.events.c) self.end(.lines);
    while (true) {
        var buf: [Screen.max_replies]u8 = undefined;
        const replies = self.console.takeReplies(&buf);
        // an answer that has no room is lost, as in a terminal
        in.writeText(replies) catch {};
        if (!self.wake() and replies.len == 0) break;
    }
    const ready = in.waiting().len != 0;
    if (ready != self.ready) self.driver.setReady(ready);
    self.ready = ready;
}

/// Tries the calls that wait again; whether one went on.
fn wake(self: *Server) bool {
    var any = false;
    var i: usize = 0;
    while (i < self.waits.items.len) {
        const request = self.waits.items[i];
        const status = self.attempt(request, true);
        if (status == .pending) {
            i += 1;
            continue;
        }
        any = true;
        _ = self.waits.orderedRemove(i);
        self.answerLate(request, status);
    }
    return any;
}

fn answerLate(self: *Server, request: *Request, status: messages.Status) void {
    request.answer.status = status;
    if (trace) |t| t(request, status);
    request.sendOutput(&self.driver, .late);
    self.driver.complete(&request.answer);
    self.free(request);
}

fn free(self: *Server, request: *Request) void {
    request.deinit(self.gpa);
    self.gpa.destroy(request);
}

/// Whose waits are over.
const Gone = union(enum) { client: usize, object: usize, reads_of_text, lines, lines_nowhere };

fn giveUp(self: *Server, gone: Gone) void {
    self.lock.lockUncancelable(self.io);
    defer self.leave();
    self.end(gone);
}

fn end(self: *Server, gone: Gone) void {
    var i: usize = 0;
    while (i < self.waits.items.len) {
        const request = self.waits.items[i];
        const theirs = switch (gone) {
            .client => |c| request.message.descriptor.process == c,
            .object => |o| request.message.descriptor.object == o,
            .reads_of_text => request.call == .read,
            .lines => request.line != null,
            // their buffer is gone
            .lines_nowhere => if (request.line) |line| self.console.buffers.find(line.buffer) == null else false,
        };
        if (!theirs) {
            i += 1;
            continue;
        }
        _ = self.waits.orderedRemove(i);
        self.answerLate(request, if (gone == .client) .thread_is_terminating else .alerted);
    }
}

/// The terminal is closed: every program is told (`CTRL_CLOSE_EVENT`), and
/// Windows ends those that do not end by themselves, for which it waits some
/// seconds each. Without `lock` held; `destroy` comes after it.
pub fn hangUp(self: *Server) void {
    _ = self.signal(.close);
}

fn serve(self: *Server) void {
    defer self.finish();
    var request = self.gpa.create(Request) catch return;
    request.* = .{};
    defer self.free(request);
    var connection: messages.Connection = undefined;
    var answered = false;
    while (true) {
        self.driver.next(if (answered) &request.answer else null, &request.message) catch |err| switch (err) {
            error.Ended, error.Stopped => return,
            // the client of the last answer is gone; without one, the driver is
            error.Failed => {
                if (!answered) return;
                answered = false;
                continue;
            },
        };
        request.begin(self.gpa);
        const status = self.take(request, &connection);
        answered = status != .pending;
        if (answered) {
            request.answer.status = status;
            if (trace) |t| t(request, status);
            request.sendOutput(&self.driver, .serving);
        } else {
            // `first` made this one, and the other waits
            request = self.spare.?;
            self.spare = null;
        }
    }
}

fn tell(self: *Server) void {
    if (self.changed) |c| c.tell();
}

/// The last program has left: the terminal is as the first one found it.
fn finish(self: *Server) void {
    defer self.tell();
    self.lock.lockUncancelable(self.io);
    defer self.lock.unlock(self.io);
    self.console.buffers.activate(self.gpa, &self.console.buffers.first) catch {};
}

fn take(self: *Server, request: *Request, connection: *messages.Connection) messages.Status {
    const descriptor = &request.message.descriptor;
    switch (descriptor.kind) {
        .connect => return self.locked(handles.connect, .{ request, &self.driver, connection }),
        .disconnect => return self.disconnect(descriptor.process),
        .create_object => return self.locked(handles.open, .{request}),
        .close_object => {
            self.giveUp(.{ .object = descriptor.object });
            self.lock.lockUncancelable(self.io);
            defer self.leave();
            handles.close(&self.console, descriptor.object);
            self.end(.lines_nowhere);
            return .success;
        },
        .raw_read => {
            request.call = .read;
            request.body(bodies.Read).* = std.mem.zeroInit(bodies.Read, .{ .ctrl_z = 1 });
        },
        .raw_write => {
            request.call = .write;
            request.body(bodies.Write).* = .{ .bytes = 0, .unicode = 0 };
        },
        .raw_flush => request.call = .flush_input,
        .call => return self.call(request),
        _ => return .unsuccessful,
    }
    return self.first(request);
}

/// Answers a call as it comes. One that must wait is kept in `waits`, and
/// `spare` is there for the next.
fn first(self: *Server, request: *Request) messages.Status {
    if (request.call == .write) {
        const status = self.write(request, false);
        if (status != .pending) return status;
    }
    self.lock.lockUncancelable(self.io);
    defer self.leave();
    const status = self.attempt(request, true);
    if (status != .pending) return status;
    self.waits.ensureUnusedCapacity(self.gpa, 1) catch return .no_memory;
    const next = self.gpa.create(Request) catch return .no_memory;
    next.* = .{};
    self.spare = next;
    self.waits.appendAssumeCapacity(request);
    if (request.call != .write) self.read_waited = true;
    return .pending;
}

/// Answers a call, or gives `pending` with nothing changed.
fn attempt(self: *Server, request: *Request, held: bool) messages.Status {
    if (request.call == .write) return self.write(request, held);
    return answers.answer(&self.console, request, &self.driver) catch |err| statusOf(err);
}

/// One of `handles`' functions, with `lock` held for it.
fn locked(self: *Server, comptime function: anytype, arguments: anytype) messages.Status {
    self.lock.lockUncancelable(self.io);
    defer self.leave();
    return @call(.auto, function, .{&self.console} ++ arguments) catch |err| statusOf(err);
}

fn disconnect(self: *Server, number: usize) messages.Status {
    self.giveUp(.{ .client = number });
    self.lock.lockUncancelable(self.io);
    defer self.leave();
    handles.disconnect(&self.console, number);
    self.end(.lines_nowhere);
    return .success;
}

fn call(self: *Server, request: *Request) messages.Status {
    const head = @sizeOf(messages.CallHeader);
    const header = request.message.u.call.header;
    const which = switch (calls.lookup(header.number)) {
        .call => |c| c,
        .deprecated => return .not_implemented,
        .unknown => return .illegal_function,
    };
    const size = request.message.descriptor.input_size;
    if (size < head or header.body_size > messages.max_body or header.body_size > size - head or header.body_size < which.bodySize()) return .illegal_function;
    request.input_offset = head + header.body_size;
    request.output_offset = header.body_size;
    // the body goes back to the client, changed or not
    request.answer.write = .{ .data = &request.message.u.call.body, .size = header.body_size };
    request.call = which;
    return self.first(request);
}

fn statusOf(err: Request.DataError) messages.Status {
    return switch (err) {
        error.OutOfMemory => .no_memory,
        error.Failed => .unsuccessful,
    };
}

/// Writes the request's input into the screen; without the lock `held`, it
/// is taken for each piece.
fn write(self: *Server, request: *Request, held: bool) messages.Status {
    const allowed = Wanted.output_write.check(request.object());
    if (allowed != .success) return allowed;
    const in = request.input(self.gpa, &self.driver) catch |err| return statusOf(err);
    const unicode = request.body(bodies.Write).unicode != 0;
    var text: [codepage.Decoder.max_out]u8 = undefined;
    while (request.done < in.len) {
        if (!held) self.lock.lockUncancelable(self.io);
        defer if (!held) self.leave();
        if (self.console.input.suspended) return .pending;
        const piece = in[request.done..@min(in.len, request.done + codepage.Decoder.max_in)];
        request.done += piece.len;
        self.console.write(self.console.bufferOf(request.object()), if (unicode)
            self.utf16.next(std.mem.bytesAsSlice(u16, piece[0 .. piece.len & ~@as(usize, 1)]), &text)
        else
            self.decoder.next(self.console.output_page, piece, &text));
    }
    request.body(bodies.Write).bytes = @intCast(in.len);
    request.answer.information = in.len;
    return .success;
}

const ghostty = @import("../../../vt/ghostty.zig");

test {
    if (ghostty.available) {
        _ = @import("_test/server.zig");
        _ = @import("_test/buffers.zig");
        _ = @import("Clients.zig");
        _ = @import("Histories.zig");
        _ = @import("Aliases.zig");
        _ = @import("Layout.zig");
        _ = @import("units.zig");
        _ = @import("_test/recorded/__root__.zig");
    }
}
