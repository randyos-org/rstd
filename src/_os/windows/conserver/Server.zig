//! A console's server on a thread of this process, in the place of Windows'
//! `conhost.exe`: it answers the programs attached to a console of the
//! driver's (`Driver`) and writes what they write into an `rstd.vt` screen.
//! No host process and no pipes; no window.
//!
//! So far it takes output alone, `WriteConsole` and `WriteFile`, as text with
//! VT sequences, bytes as UTF-8; every other call is answered as not
//! implemented (chasingdaylight/riptide#572 has the steps to come).
const std = @import("std");
const win32 = @import("win32");
const Screen = @import("../../../vt/Screen.zig");
const conpty = @import("../conpty.zig");
const Job = @import("../job.zig").Job;
const Driver = @import("Driver.zig");
const Utf16 = @import("Utf16.zig");
const bodies = @import("bodies.zig");
const calls = @import("calls.zig");
const ctrl = @import("ctrl.zig");
const messages = @import("messages.zig");

const Server = @This();
const Allocator = std.mem.Allocator;

gpa: Allocator,
io: std.Io,
driver: Driver,
/// What `spawn` hands Windows as the pseudo console.
handle: messages.PseudoConsole,
/// Written on the serving thread, with `lock` held.
screen: *Screen,
lock: *std.Io.Mutex,
thread: ?std.Thread = null,
/// The programs attached, in the order they came, with `clients_lock` held.
clients: std.ArrayList(Client) = .empty,
clients_lock: std.Io.Mutex = .init,
last_client: usize = 0,
/// Half a character between two writes.
utf16: Utf16 = .{},

const Client = struct {
    /// The server's number for it.
    number: usize,
    process_id: u32,
};

/// The server's numbers for the objects clients open.
const Object = enum(usize) { input = 1, output = 2, _ };

/// A console with no programs yet, served from here on. `screen` is written
/// with `lock` held, on a thread of the server's own; both stay where they
/// are until `destroy`.
pub fn create(gpa: Allocator, io: std.Io, screen: *Screen, lock: *std.Io.Mutex) (Allocator.Error || error{CannotCreate})!*Server {
    const self = try gpa.create(Server);
    errdefer gpa.destroy(self);
    var driver = try Driver.open();
    errdefer driver.close();
    self.* = .{ .gpa = gpa, .io = io, .driver = driver, .handle = .{ .reference = driver.reference }, .screen = screen, .lock = lock };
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
    self.clients.deinit(self.gpa);
    self.gpa.destroy(self);
}

/// Sends every program attached `event`; from any thread. How many Windows
/// took it for.
pub fn signal(self: *Server, event: ctrl.Event) usize {
    self.clients_lock.lockUncancelable(self.io);
    defer self.clients_lock.unlock(self.io);
    var n: usize = 0;
    for (self.clients.items) |client| {
        if (ctrl.send(client.process_id, event)) n += 1;
    }
    return n;
}

fn serve(self: *Server) void {
    var message: messages.Message = undefined;
    var connection: messages.Connection = undefined;
    var answer: messages.Complete = undefined;
    var answered = false;
    while (true) {
        self.driver.next(if (answered) &answer else null, &message) catch |err| switch (err) {
            error.Ended, error.Stopped => return,
            // the client of the last answer is gone; without one, the driver is
            error.Failed => {
                if (!answered) return;
                answered = false;
                continue;
            },
        };
        answer = .{ .id = message.descriptor.id };
        answered = true;
        switch (message.descriptor.kind) {
            .connect => self.connect(&message, &connection, &answer),
            .disconnect => self.disconnect(message.descriptor.process),
            .create_object => createObject(&message, &answer),
            .close_object, .raw_flush => {},
            .raw_write => answer.status = if (self.write(&message, 0, false)) .success else .unsuccessful,
            .raw_read => answer.status = .not_implemented,
            .call => self.call(&message, &answer),
            _ => answer.status = .unsuccessful,
        }
        if (message.descriptor.kind == .raw_write and answer.status == .success) answer.information = message.descriptor.input_size;
    }
}

fn connect(self: *Server, message: *const messages.Message, connection: *messages.Connection, answer: *messages.Complete) void {
    self.clients_lock.lockUncancelable(self.io);
    defer self.clients_lock.unlock(self.io);
    self.last_client += 1;
    self.clients.append(self.gpa, .{ .number = self.last_client, .process_id = @truncate(message.descriptor.process) }) catch {
        answer.status = .no_memory;
        return;
    };
    connection.* = .{ .process = self.last_client, .input = @backingInt(Object.input), .output = @backingInt(Object.output) };
    answer.information = @sizeOf(messages.Connection);
    answer.write = .{ .data = connection, .size = @sizeOf(messages.Connection) };
}

fn disconnect(self: *Server, number: usize) void {
    self.clients_lock.lockUncancelable(self.io);
    defer self.clients_lock.unlock(self.io);
    for (self.clients.items, 0..) |client, i| {
        if (client.number != number) continue;
        _ = self.clients.orderedRemove(i);
        return;
    }
}

fn createObject(message: *const messages.Message, answer: *messages.Complete) void {
    const wanted = message.u.create;
    const object: Object = switch (wanted.type) {
        .input => .input,
        .output => .output,
        // read or write alone says which; both does not
        .generic => switch (wanted.access >> 30) {
            2 => .input,
            1 => .output,
            else => return refuse(answer, .invalid_parameter),
        },
        .new_output => return refuse(answer, .not_implemented),
        _ => return refuse(answer, .invalid_parameter),
    };
    answer.information = @backingInt(object);
}

fn refuse(answer: *messages.Complete, status: messages.Status) void {
    answer.status = status;
}

fn call(self: *Server, message: *messages.Message, answer: *messages.Complete) void {
    const head = @sizeOf(messages.CallHeader);
    const header = message.u.call.header;
    const which = switch (calls.lookup(header.number)) {
        .call => |c| c,
        .deprecated => return refuse(answer, .not_implemented),
        .unknown => return refuse(answer, .illegal_function),
    };
    const input = message.descriptor.input_size;
    if (input < head or header.body_size > messages.max_body or header.body_size > input - head or header.body_size < which.bodySize()) return refuse(answer, .illegal_function);
    // the body goes back to the client, changed or not
    answer.write = .{ .data = &message.u.call.body, .size = header.body_size };
    switch (which) {
        .write => {
            const body: *bodies.Write = @ptrCast(&message.u.call.body);
            const offset = head + header.body_size;
            if (self.write(message, offset, body.unicode != 0)) {
                body.bytes = input - offset;
                answer.information = body.bytes;
            } else answer.status = .unsuccessful;
        },
        // what Windows' host answers where the code page is not an East Asian one
        .get_lang_id => answer.status = .not_supported,
        else => answer.status = .not_implemented,
    }
}

/// Writes the message's input from `offset` on into the screen; false where
/// it could not be read, its client gone.
fn write(self: *Server, message: *const messages.Message, offset: u32, unicode: bool) bool {
    var bytes: [8192]u8 align(2) = undefined;
    var text: [Utf16.maxBytes(bytes.len / 2)]u8 = undefined;
    var at = offset;
    while (at < message.descriptor.input_size) {
        const piece = bytes[0..@min(message.descriptor.input_size - at, bytes.len)];
        self.driver.readInput(message, at, piece) catch return false;
        at += @intCast(piece.len);
        const utf8 = if (unicode) self.utf16.next(std.mem.bytesAsSlice(u16, piece[0 .. piece.len & ~@as(usize, 1)]), &text) else piece;
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        self.screen.feed(utf8);
    }
    return true;
}

const ghostty = @import("../../../vt/ghostty.zig");

test {
    if (ghostty.available) _ = @import("_test/server.zig");
}
