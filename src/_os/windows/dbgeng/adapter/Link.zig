//! The adapter's end of its connection, a pipe or two: a thread reads the
//! client's messages, so that the engine can be waited for meanwhile, and
//! what is sent is framed and written at once.

const std = @import("std");
const win32 = @import("win32");
const base = @import("../../../../lsp/base.zig");

const Allocator = std.mem.Allocator;
const HANDLE = win32.foundation.HANDLE;
const kernel32 = win32.kernel32;
const Link = @This();

/// For the bodies, on two threads.
gpa: Allocator,
io: std.Io,
input: HANDLE,
output: HANDLE,
mutex: std.Io.Mutex = .init,
/// The bodies read, the oldest first.
queue: std.ArrayList([]u8) = .empty,
/// The client's end was closed, or sent what is no message.
ended: bool = false,
/// Signaled where there is something in `queue`, or `ended`.
wake: HANDLE,
thread: ?std.Thread = null,

pub const Error = Allocator.Error || error{CannotStart};

pub fn init(l: *Link, gpa: Allocator, io: std.Io, input: HANDLE, output: HANDLE) Error!void {
    // the program debugged inherits neither, nor keeps the client waiting
    // for the end of what this process writes
    for ([_]HANDLE{ input, output }) |h| _ = kernel32.SetHandleInformation(h, 1, .{});
    const wake = kernel32.CreateEventW(null, 0, 0, null) orelse return error.CannotStart;
    errdefer _ = kernel32.CloseHandle(wake);
    l.* = .{ .gpa = gpa, .io = io, .input = input, .output = output, .wake = wake };
    l.thread = std.Thread.spawn(.{}, readAll, .{l}) catch return error.CannotStart;
}

/// Ends the reading, also in the middle of it.
pub fn deinit(l: *Link) void {
    if (l.thread) |t| {
        while (kernel32.WaitForSingleObject(t.getHandle(), 10) != win32.foundation.WAIT_OBJECT_0) _ = kernel32.CancelSynchronousIo(t.getHandle());
        t.join();
    }
    for (l.queue.items) |b| l.gpa.free(b);
    l.queue.deinit(l.gpa);
    _ = kernel32.CloseHandle(l.wake);
}

fn readAll(l: *Link) void {
    l.read() catch {};
    l.mutex.lockUncancelable(l.io);
    l.ended = true;
    l.mutex.unlock(l.io);
    _ = kernel32.SetEvent(l.wake);
}

fn read(l: *Link) (Allocator.Error || base.Reader.Error)!void {
    var reader: base.Reader = .{};
    defer reader.deinit(l.gpa);
    var buf: [8192]u8 = undefined;
    while (true) {
        var got: u32 = 0;
        if (kernel32.ReadFile(l.input, &buf, buf.len, &got, null) == 0 or got == 0) return;
        try reader.feed(l.gpa, buf[0..got]);
        while (try reader.next()) |body| {
            const copy = try l.gpa.dupe(u8, body);
            errdefer l.gpa.free(copy);
            l.mutex.lockUncancelable(l.io);
            defer l.mutex.unlock(l.io);
            try l.queue.append(l.gpa, copy);
            _ = kernel32.SetEvent(l.wake);
        }
    }
}

pub const Next = union(enum) { none, ended, body: []u8 };

/// The next message's body, for the caller to free, waited for `ms`.
pub fn next(l: *Link, ms: u32) Next {
    const now = l.take();
    if (now != .none or ms == 0) return now;
    _ = kernel32.WaitForSingleObject(l.wake, ms);
    return l.take();
}

fn take(l: *Link) Next {
    l.mutex.lockUncancelable(l.io);
    defer l.mutex.unlock(l.io);
    if (l.queue.items.len != 0) return .{ .body = l.queue.orderedRemove(0) };
    return if (l.ended) .ended else .none;
}

/// Sends `body`; a client that is gone is seen by `next`.
pub fn send(l: *Link, body: []const u8) Allocator.Error!void {
    const text = try base.frame(l.gpa, body);
    defer l.gpa.free(text);
    var done: usize = 0;
    while (done < text.len) {
        var put: u32 = 0;
        if (kernel32.WriteFile(l.output, text[done..].ptr, @intCast(text.len - done), &put, null) == 0) return;
        done += put;
    }
}
