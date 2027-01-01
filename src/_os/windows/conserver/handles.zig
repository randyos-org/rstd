//! What programs open and close of a console: their connection, with the
//! input and the output they start with, and the handles after it. With the
//! screen's lock held. Learned from microsoft/terminal's
//! `src/server/IoDispatchers.cpp` and `src/host/directio.cpp`.
const Buffer = @import("Buffer.zig");
const Console = @import("Console.zig");
const Driver = @import("Driver.zig");
const Request = @import("Request.zig");
const messages = @import("messages.zig");
const objects = @import("object.zig");
const policy = @import("policy.zig");

const Error = Request.DataError;
const Object = objects.Object;
const Status = messages.Status;

fn number(console: *Console, kind: Object.Kind, access: u32, buffer: Buffer.Number) usize {
    console.serial +%= 1;
    var object: Object = .with(kind, access, console.serial);
    object.buffer = buffer;
    return object.id();
}

/// A new handle on the active buffer.
fn output(console: *Console, access: u32) usize {
    const buffer = console.bufferOf(null);
    buffer.handles += 1;
    return number(console, .output, access, buffer.number);
}

/// `connection` is the answer's, and stays until it is sent.
pub fn connect(console: *Console, request: *Request, driver: *const Driver, connection: *messages.Connection) Error!Status {
    const gpa = console.gpa;
    const in = try request.input(gpa, driver);
    if (in.len < @sizeOf(messages.ConnectInfo)) return .invalid_parameter;
    const info: *const messages.ConnectInfo = @ptrCast(in);
    if (info.title_length / 2 >= info.title.len) return .invalid_parameter;
    if (console.clients.last == 0) try console.begin(gpa, info.title[0 .. info.title_length / 2]);
    const exe = info.exe[0..@min(info.exe.len, info.exe_length / 2)];
    const process: u32 = @truncate(request.message.descriptor.process);
    const client = try console.clients.add(gpa, process, info.process_group, exe);
    const kept = &console.clients.list.items[console.clients.list.items.len - 1];
    kept.buffer = console.buffers.active;
    kept.trusted = policy.trusts(process);
    errdefer _ = console.clients.remove(client);
    try console.histories.add(gpa, exe, client);
    const all = objects.generic_read | objects.generic_write;
    connection.* = .{ .process = client, .input = number(console, .input, all, Buffer.main), .output = output(console, all) };
    request.answer.information = @sizeOf(messages.Connection);
    request.answer.write = .{ .data = connection, .size = @sizeOf(messages.Connection) };
    return .success;
}

/// The program is gone; the handles it started with have no message.
pub fn disconnect(console: *Console, client: usize) void {
    const gone = console.clients.remove(client) orelse return;
    console.rests.removeClient(console.gpa, client);
    console.histories.removeClient(client);
    console.buffers.close(console.gpa, gone.buffer);
}

const text_mode: u32 = 1;

pub fn open(console: *Console, request: *Request) Error!Status {
    const wanted = request.message.u.create;
    const access = wanted.access;
    const kind: messages.ObjectType = switch (wanted.type) {
        // read or write alone says which; both does not
        .generic => switch (access >> 30) {
            2 => .input,
            1 => .output,
            else => return .invalid_parameter,
        },
        else => |t| t,
    };
    request.answer.information = switch (kind) {
        .input => number(console, .input, access, Buffer.main),
        .output => output(console, access),
        .new_output => new: {
            if (request.message.u.create.buffer.flags & ~text_mode != 0) return .invalid_parameter;
            break :new number(console, .output, access, (try console.buffers.add(console.gpa)).number);
        },
        .generic, _ => return .invalid_parameter,
    };
    return .success;
}

pub fn close(console: *Console, id: usize) void {
    console.rests.remove(console.gpa, id);
    const object = Object.of(id) orelse return;
    if (object.kind == .output) console.buffers.close(console.gpa, object.buffer);
}

/// `SetConsoleActiveScreenBuffer`.
pub fn setActive(console: *Console, request: *Request) Error!Status {
    const object = request.object();
    const status = objects.Wanted.output_write.check(object);
    if (status != .success) return status;
    try console.buffers.activate(console.gpa, console.bufferOf(object));
    return .success;
}
