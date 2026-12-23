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
const Driver = @import("Driver.zig");
const Console = @import("Console.zig");
const objects = @import("object.zig");
const Object = objects.Object;
const Request = @import("Request.zig");
const Utf16 = @import("Utf16.zig");
const bodies = @import("bodies.zig");
const calls = @import("calls.zig");
const codepage = @import("codepage.zig");
const ctrl = @import("ctrl.zig");
const messages = @import("messages.zig");
const queries = @import("queries.zig");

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
thread: ?std.Thread = null,
/// The programs attached, in the order they came, with `clients_lock` held.
clients: std.ArrayList(Client) = .empty,
clients_lock: std.Io.Mutex = .init,
last_client: usize = 0,
/// Half a character between two writes, of each kind of text.
utf16: Utf16 = .{},
decoder: codepage.Decoder = .{},

const Client = struct {
    /// The server's number for it.
    number: usize,
    process_id: u32,
};

/// A console with no programs yet, served from here on. `screen` is written
/// with `lock` held, on a thread of the server's own; both stay where they
/// are until `destroy`.
pub fn create(gpa: Allocator, io: std.Io, screen: *Screen, lock: *std.Io.Mutex) (Allocator.Error || error{CannotCreate})!*Server {
    const self = try gpa.create(Server);
    errdefer gpa.destroy(self);
    var driver = try Driver.open();
    errdefer driver.close();
    lock.lockUncancelable(io);
    defer lock.unlock(io);
    self.* = .{ .gpa = gpa, .io = io, .driver = driver, .handle = .{ .reference = driver.reference }, .console = .init(screen), .lock = lock };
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
    self.console.deinit(self.gpa);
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
    var request: Request = .{};
    defer request.deinit(self.gpa);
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
        answered = true;
        request.answer.status = self.take(&request, &connection);
        request.sendOutput(&self.driver, .serving);
    }
}

fn take(self: *Server, request: *Request, connection: *messages.Connection) messages.Status {
    return switch (request.message.descriptor.kind) {
        .connect => self.connect(request, connection),
        .disconnect => self.disconnect(request.message.descriptor.process),
        .create_object => createObject(request),
        .close_object, .raw_flush => .success,
        .raw_write => self.write(request, false),
        .raw_read => .not_implemented,
        .call => self.call(request),
        _ => .unsuccessful,
    };
}

fn connect(self: *Server, request: *Request, connection: *messages.Connection) messages.Status {
    const in = request.input(self.gpa, &self.driver) catch |err| return statusOf(err);
    if (in.len < @sizeOf(messages.ConnectInfo)) return .invalid_parameter;
    const info: *const messages.ConnectInfo = @ptrCast(in);
    if (info.title_length / 2 >= info.title.len) return .invalid_parameter;
    self.clients_lock.lockUncancelable(self.io);
    defer self.clients_lock.unlock(self.io);
    if (self.last_client == 0) {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        self.console.begin(self.gpa, info.title[0 .. info.title_length / 2]) catch return .no_memory;
    }
    self.last_client += 1;
    self.clients.append(self.gpa, .{ .number = self.last_client, .process_id = @truncate(request.message.descriptor.process) }) catch return .no_memory;
    const input: Object = .{ .kind = .input, .read = true, .write = true };
    const output: Object = .{ .kind = .output, .read = true, .write = true };
    connection.* = .{ .process = self.last_client, .input = input.id(), .output = output.id() };
    request.answer.information = @sizeOf(messages.Connection);
    request.answer.write = .{ .data = connection, .size = @sizeOf(messages.Connection) };
    return .success;
}

fn disconnect(self: *Server, number: usize) messages.Status {
    self.clients_lock.lockUncancelable(self.io);
    defer self.clients_lock.unlock(self.io);
    for (self.clients.items, 0..) |client, i| {
        if (client.number != number) continue;
        _ = self.clients.orderedRemove(i);
        break;
    }
    return .success;
}

fn createObject(request: *Request) messages.Status {
    const wanted = request.message.u.create;
    const kind: Object.Kind = switch (wanted.type) {
        .input => .input,
        .output => .output,
        // read or write alone says which; both does not
        .generic => switch (wanted.access >> 30) {
            2 => .input,
            1 => .output,
            else => return .invalid_parameter,
        },
        .new_output => return .not_implemented,
        _ => return .invalid_parameter,
    };
    request.answer.information = Object.with(kind, wanted.access).id();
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
    const input = request.message.descriptor.input_size;
    if (input < head or header.body_size > messages.max_body or header.body_size > input - head or header.body_size < which.bodySize()) return .illegal_function;
    request.input_offset = head + header.body_size;
    request.output_offset = header.body_size;
    // the body goes back to the client, changed or not
    request.answer.write = .{ .data = &request.message.u.call.body, .size = header.body_size };
    if (which == .write) return self.write(request, request.body(bodies.Write).unicode != 0);
    self.lock.lockUncancelable(self.io);
    defer self.lock.unlock(self.io);
    return self.answer(which, request) catch |err| statusOf(err);
}

fn answer(self: *Server, which: calls.Call, request: *Request) Request.DataError!messages.Status {
    const console = &self.console;
    return switch (which) {
        .get_mode => queries.getMode(console, request),
        .set_mode => queries.setMode(console, request),
        .get_code_page => queries.getCodePage(console, request),
        .set_code_page => queries.setCodePage(console, request),
        .get_lang_id => queries.getLangId(console, request),
        .get_cursor => queries.getCursor(console, request),
        .set_cursor => queries.setCursor(console, request),
        .set_cursor_position => queries.setCursorPosition(console, request),
        .set_text_attribute => queries.setTextAttribute(console, request),
        .get_screen_buffer_info => queries.getScreenBufferInfo(console, request),
        .get_largest_window_size => queries.getLargestWindowSize(console, request),
        .get_title => try queries.getTitle(console, request, self.gpa),
        .set_title => try queries.setTitle(console, request, self.gpa, &self.driver),
        else => .not_implemented,
    };
}

fn statusOf(err: Request.DataError) messages.Status {
    return switch (err) {
        error.OutOfMemory => .no_memory,
        error.Failed => .unsuccessful,
    };
}

/// Writes the request's input into the screen, taking the lock for each
/// piece.
fn write(self: *Server, request: *Request, unicode: bool) messages.Status {
    const object = request.object() orelse return .invalid_handle;
    const allowed = objects.Wanted.output_write.check(object);
    if (allowed != .success) return allowed;
    const in = request.input(self.gpa, &self.driver) catch |err| return statusOf(err);
    var text: [codepage.Decoder.max_out]u8 = undefined;
    var at: usize = 0;
    while (at < in.len) {
        const piece = in[at..@min(in.len, at + codepage.Decoder.max_in)];
        at += piece.len;
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        self.console.write(if (unicode)
            self.utf16.next(std.mem.bytesAsSlice(u16, piece[0 .. piece.len & ~@as(usize, 1)]), &text)
        else
            self.decoder.next(self.console.output_page, piece, &text));
    }
    if (request.output_offset != 0) request.body(bodies.Write).bytes = @intCast(in.len);
    request.answer.information = in.len;
    return .success;
}

const ghostty = @import("../../../vt/ghostty.zig");

test {
    if (ghostty.available) {
        _ = @import("_test/server.zig");
        _ = @import("_test/compare.zig");
    }
}
