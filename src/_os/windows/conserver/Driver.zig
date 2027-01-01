//! A new console of the console driver (ConDrv), from the server's side: the
//! handles that make it and the control calls that serve it. The server's
//! handle makes the console, the reference keeps it and is what the programs
//! started in it take. Learned from microsoft/terminal's
//! `src/server/DeviceHandle.cpp`, `WinNTControl.cpp`, `ConDrvDeviceComm.cpp`
//! and `src/winconpty/winconpty.cpp` (the commit in `upstream.txt`).
const std = @import("std");
const win32 = @import("win32");
const messages = @import("messages.zig");

const Driver = @This();
const kernel32 = win32.kernel32;
const foundation = win32.foundation;
const programming = win32.system.windows_programming;
const HANDLE = foundation.HANDLE;
const OVERLAPPED = win32.system.io.OVERLAPPED;
const INFINITE = std.math.maxInt(u32);

/// The console's server; one per open.
server: HANDLE,
/// Null once given up (`release`).
reference: ?HANDLE,
/// Set while there is input; the driver has clients wait on it.
input_event: HANDLE,
/// Signaled as a control call of the serving thread ends, and as one of
/// whoever answers a call that waited (`From`).
io_event: HANDLE,
late_event: HANDLE,
/// Signaled by `stop`.
stop_event: HANDLE,

/// A new console with no programs yet.
pub fn open() error{CannotCreate}!Driver {
    const server = try openDevice(null, "\\Device\\ConDrv\\Server", generic_all, 0);
    errdefer _ = kernel32.CloseHandle(server);
    const reference = try openDevice(server, "\\Reference", generic_read_write | synchronize, synchronous);
    errdefer _ = kernel32.CloseHandle(reference);
    const input_event = try event();
    errdefer _ = kernel32.CloseHandle(input_event);
    const io_event = try event();
    errdefer _ = kernel32.CloseHandle(io_event);
    const late_event = try event();
    errdefer _ = kernel32.CloseHandle(late_event);
    const stop_event = try event();
    errdefer _ = kernel32.CloseHandle(stop_event);
    const self: Driver = .{ .server = server, .reference = reference, .input_event = input_event, .io_event = io_event, .late_event = late_event, .stop_event = stop_event };
    var info: messages.ServerInformation = .{ .input_event = input_event };
    self.control(.serving, .set_server_information, std.mem.asBytes(&info), &.{}) catch return error.CannotCreate;
    return self;
}

/// Gives up the reference: `next` ends once the last program has left.
pub fn release(self: *Driver) void {
    if (self.reference) |h| _ = kernel32.CloseHandle(h);
    self.reference = null;
}

/// Ends the console: what still runs in it finds no console any more.
/// No other call may be under way.
pub fn close(self: *Driver) void {
    self.release();
    _ = kernel32.CloseHandle(self.server);
    _ = kernel32.CloseHandle(self.input_event);
    _ = kernel32.CloseHandle(self.io_event);
    _ = kernel32.CloseHandle(self.late_event);
    _ = kernel32.CloseHandle(self.stop_event);
}

pub const NextError = error{
    /// The last program has left, and the reference is given up.
    Ended,
    /// `stop` was called.
    Stopped,
    /// The driver took neither: a client may have gone before its answer.
    Failed,
};

/// Gives the driver `answer`, if any, and waits for the next message. The
/// answer's data may lie in `message`.
pub fn next(self: *const Driver, answer: ?*messages.Complete, message: *messages.Message) NextError!void {
    // a client that never lets it wait must not keep it from ending
    if (kernel32.WaitForSingleObject(self.stop_event, 0) == foundation.WAIT_OBJECT_0) return error.Stopped;
    return self.control(.serving, .read_io, if (answer) |a| std.mem.asBytes(a) else &.{}, std.mem.asBytes(message));
}

/// Makes a waiting `next` end, and later ones; from any thread.
pub fn stop(self: *const Driver) void {
    _ = kernel32.SetEvent(self.stop_event);
}

/// Reads the client's input for `message` from `offset` into `out`, whole.
pub fn readInput(self: *const Driver, message: *const messages.Message, offset: u32, out: []u8) error{Failed}!void {
    var op: messages.Operation = .{ .id = message.descriptor.id, .buffer = .{ .data = out.ptr, .size = @intCast(out.len), .offset = offset } };
    self.control(.serving, .read_input, std.mem.asBytes(&op), &.{}) catch return error.Failed;
}

/// Whether there is input, which a program that waits on its input handle
/// is told.
pub fn setReady(self: *const Driver, ready: bool) void {
    _ = if (ready) kernel32.SetEvent(self.input_event) else kernel32.ResetEvent(self.input_event);
}

/// Writes `bytes` into the client's output for `message` at `offset`, before
/// its answer.
pub fn writeOutput(self: *const Driver, from: From, message: *const messages.Message, offset: u32, bytes: []u8) error{Failed}!void {
    var op: messages.Operation = .{ .id = message.descriptor.id, .buffer = .{ .data = bytes.ptr, .size = @intCast(bytes.len), .offset = offset } };
    self.control(from, .write_output, std.mem.asBytes(&op), &.{}) catch return error.Failed;
}

/// Gives `answer` to a call that waited, outside `next`.
pub fn complete(self: *const Driver, answer: *messages.Complete) void {
    // a client that is gone needs none
    self.control(.late, .complete_io, std.mem.asBytes(answer), &.{}) catch {};
}

/// Who makes a control call: the serving thread, or one that answers a call
/// that waited, one at a time (the screen's lock).
pub const From = enum { serving, late };

/// One control call, waited for.
fn control(self: *const Driver, from: From, code: messages.Control, in: []u8, out: []u8) NextError!void {
    var ov = std.mem.zeroes(OVERLAPPED);
    const done_event = if (from == .serving) self.io_event else self.late_event;
    ov.hEvent = done_event;
    if (kernel32.DeviceIoControl(self.server, @backingInt(code), if (in.len != 0) in.ptr else null, @intCast(in.len), if (out.len != 0) out.ptr else null, @intCast(out.len), null, &ov) != 0) return;
    if (kernel32.GetLastError() == .ERROR_IO_PENDING) {
        const both = [2]?HANDLE{ done_event, self.stop_event };
        const stopped = kernel32.WaitForMultipleObjects(2, &both, 0, INFINITE) != foundation.WAIT_OBJECT_0;
        if (stopped) _ = kernel32.CancelIoEx(self.server, &ov);
        var n: u32 = 0;
        const done = kernel32.GetOverlappedResult(self.server, &ov, &n, 1) != 0;
        if (stopped) return error.Stopped;
        if (done) return;
    }
    return switch (kernel32.GetLastError()) {
        .ERROR_PIPE_NOT_CONNECTED => error.Ended,
        else => error.Failed,
    };
}

fn event() error{CannotCreate}!HANDLE {
    return kernel32.CreateEventW(null, 1, 0, null) orelse error.CannotCreate;
}

const generic_all: u32 = 0x10000000;
const generic_read_write: u32 = 0xC0000000;
const synchronize: u32 = 0x00100000;
/// `FILE_SHARE_READ`, `_WRITE` and `_DELETE`.
const share_all: u32 = 7;
/// `FILE_SYNCHRONOUS_IO_NONALERT`.
const synchronous: u32 = 0x20;
/// `OBJ_CASE_INSENSITIVE`.
const case_insensitive: u32 = 0x40;

/// A file of the driver, `name` relative to `root` if given; the handle is
/// not inherited by programs started.
fn openDevice(root: ?HANDLE, comptime name: []const u8, access: u32, options: u32) error{CannotCreate}!HANDLE {
    const name16 = std.unicode.utf8ToUtf16LeStringLiteral(name);
    var string: foundation.UNICODE_STRING = .{ .Length = name16.len * 2, .MaximumLength = name16.len * 2 + 2, .Buffer = @constCast(name16.ptr) };
    var attributes: programming.OBJECT_ATTRIBUTES = .{
        .Length = @sizeOf(programming.OBJECT_ATTRIBUTES),
        .RootDirectory = root,
        .ObjectName = &string,
        .Attributes = case_insensitive,
        .SecurityDescriptor = null,
        .SecurityQualityOfService = null,
    };
    var io_status: programming.IO_STATUS_BLOCK = undefined;
    var handle: ?HANDLE = null;
    if (win32.ntdll.NtOpenFile(&handle, access, &attributes, &io_status, share_all, options) != .SUCCESS) return error.CannotCreate;
    return handle orelse error.CannotCreate;
}

test {
    _ = @import("_test/driver.zig");
}
