//! Named pipes between a program and its own clients on the same machine:
//! a server end whose access list grants the user who made it alone, which
//! refuses remote clients and cannot take the name of a pipe already made,
//! in bytes; and a client end, which can check the process at the other
//! end. Reads and writes wait, each on the thread that makes it, and are
//! overlapped underneath so that another thread can cancel them.
const std = @import("std");
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const kernel32 = win32.kernel32;
const advapi32 = win32.advapi32;
const security = win32.security;
const fs = win32.storage.file_system;
const pipes = win32.system.pipes;
const HANDLE = win32.foundation.HANDLE;
const OVERLAPPED = win32.system.io.OVERLAPPED;
const INFINITE = std.math.maxInt(u32);

/// The prefix of a local pipe's name.
pub const prefix = "\\\\.\\pipe\\";

pub const Error = error{
    /// The pipe could not be made, its name taken or its security not set.
    CannotCreate,
    /// No pipe of that name is open.
    NotFound,
    /// The pipe is there but could not be opened.
    CannotConnect,
    /// The other end closed, or the operation was canceled.
    Closed,
};

/// The server's end, waiting for clients one at a time.
pub const Server = struct {
    name: [:0]u16,
    /// The instance waiting for the next client.
    pending: ?HANDLE = null,
    /// Signaled by `stop`.
    stop_event: HANDLE,
    /// The access list, and the descriptor that points to it, which each
    /// instance is made with.
    acl: []align(8) u8,
    descriptor: security.SECURITY_DESCRIPTOR,
    made: bool = false,

    /// A pipe named `prefix` and `name`, open to this process's user alone.
    pub fn create(gpa: Allocator, name: []const u8) (Allocator.Error || Error)!*Server {
        const self = try gpa.create(Server);
        errdefer gpa.destroy(self);
        const full = try std.mem.concat(gpa, u8, &.{ prefix, name });
        defer gpa.free(full);
        const name16 = std.unicode.utf8ToUtf16LeAllocZ(gpa, full) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.CannotCreate,
        };
        errdefer gpa.free(name16);
        const acl = try userOnlyAcl(gpa);
        errdefer gpa.free(acl);
        const stop_event = kernel32.CreateEventW(null, 1, 0, null) orelse return error.CannotCreate;
        errdefer _ = kernel32.CloseHandle(stop_event);
        self.* = .{ .name = name16, .stop_event = stop_event, .acl = acl, .descriptor = undefined };
        if (advapi32.InitializeSecurityDescriptor(&self.descriptor, 1) == 0) return error.CannotCreate;
        if (advapi32.SetSecurityDescriptorDacl(&self.descriptor, 1, @ptrCast(acl.ptr), 0) == 0) return error.CannotCreate;
        self.pending = try self.instance();
        return self;
    }

    fn instance(self: *Server) Error!HANDLE {
        var attrs: security.SECURITY_ATTRIBUTES = .{ .nLength = @sizeOf(security.SECURITY_ATTRIBUTES), .lpSecurityDescriptor = &self.descriptor, .bInheritHandle = 0 };
        var open = fs.PIPE_ACCESS_DUPLEX;
        open.FILE_FLAG_OVERLAPPED = 1;
        // the first instance must be ours, not one another process made first
        if (!self.made) open.FILE_ATTRIBUTE_PINNED = 1;
        var mode = pipes.PIPE_REJECT_REMOTE_CLIENTS;
        mode.NOWAIT = 0;
        const h = kernel32.CreateNamedPipeW(self.name.ptr, open, mode, 255, 1 << 16, 1 << 16, 0, &attrs);
        if (h == win32.foundation.INVALID_HANDLE_VALUE) return error.CannotCreate;
        self.made = true;
        return h;
    }

    /// Waits for the next client and gives its connection; null once
    /// stopped. One thread accepts at a time.
    pub fn accept(self: *Server) Error!?Connection {
        const event = kernel32.CreateEventW(null, 1, 0, null) orelse return error.CannotConnect;
        defer _ = kernel32.CloseHandle(event);
        while (true) {
            const h = self.pending orelse return null;
            var ov = std.mem.zeroes(OVERLAPPED);
            ov.hEvent = event;
            if (kernel32.ConnectNamedPipe(h, &ov) == 0) switch (kernel32.GetLastError()) {
                .ERROR_PIPE_CONNECTED => {},
                // a client came and went before this: the instance is made ready again
                .ERROR_NO_DATA => {
                    _ = kernel32.DisconnectNamedPipe(h);
                    continue;
                },
                .ERROR_IO_PENDING => {
                    const both = [2]?HANDLE{ event, self.stop_event };
                    if (kernel32.WaitForMultipleObjects(2, &both, 0, INFINITE) != win32.foundation.WAIT_OBJECT_0) {
                        _ = kernel32.CancelIoEx(h, &ov);
                        var n: u32 = 0;
                        _ = kernel32.GetOverlappedResult(h, &ov, &n, 1);
                        return null;
                    }
                    var n: u32 = 0;
                    if (kernel32.GetOverlappedResult(h, &ov, &n, 0) == 0) {
                        _ = kernel32.DisconnectNamedPipe(h);
                        continue;
                    }
                },
                else => return error.CannotConnect,
            };
            self.pending = self.instance() catch null;
            return try Connection.init(h);
        }
    }

    /// Makes a waiting `accept` give null, and later ones; from any thread.
    pub fn stop(self: *Server) void {
        _ = kernel32.SetEvent(self.stop_event);
    }

    /// Closes the waiting instance; after `stop`, once no thread accepts.
    pub fn destroy(self: *Server, gpa: Allocator) void {
        if (self.pending) |h| _ = kernel32.CloseHandle(h);
        _ = kernel32.CloseHandle(self.stop_event);
        gpa.free(self.acl);
        gpa.free(self.name);
        gpa.destroy(self);
    }
};

/// An access list that grants this process's user everything, and no one
/// else anything, in `gpa`.
fn userOnlyAcl(gpa: Allocator) (Allocator.Error || Error)![]align(8) u8 {
    var token: ?HANDLE = null;
    if (advapi32.OpenProcessToken(kernel32.GetCurrentProcess(), security.TOKEN_QUERY, &token) == 0) return error.CannotCreate;
    defer _ = kernel32.CloseHandle(token);
    var size: u32 = 0;
    _ = advapi32.GetTokenInformation(token, security.TokenUser, null, 0, &size);
    if (size == 0) return error.CannotCreate;
    const info = try gpa.alignedAlloc(u8, .of(usize), size);
    defer gpa.free(info);
    if (advapi32.GetTokenInformation(token, security.TokenUser, @ptrCast(info.ptr), size, &size) == 0) return error.CannotCreate;
    const user: *const security.TOKEN_USER = @ptrCast(info.ptr);
    const sid = user.User.Sid orelse return error.CannotCreate;
    // ACCESS_ALLOWED_ACE's header and mask, then the SID in place of its last field
    const acl_size = @sizeOf(security.ACL) + 8 + advapi32.GetLengthSid(sid);
    const acl = try gpa.alignedAlloc(u8, .@"8", std.mem.alignForward(usize, acl_size, 4));
    errdefer gpa.free(acl);
    if (advapi32.InitializeAcl(@ptrCast(acl.ptr), @intCast(acl.len), security.ACL_REVISION) == 0) return error.CannotCreate;
    if (advapi32.AddAccessAllowedAce(@ptrCast(acl.ptr), security.ACL_REVISION, generic_all, sid) == 0) return error.CannotCreate;
    return acl;
}

const generic_all = win32.system.system_services.GENERIC_ALL;
const generic_read_write = win32.system.system_services.GENERIC_READ | win32.system.system_services.GENERIC_WRITE;

/// Opens the pipe named `prefix` and `name`, waiting a little while every
/// instance is busy. The server is not let impersonate this process.
pub fn connect(gpa: Allocator, name: []const u8) (Allocator.Error || Error)!Connection {
    const full = try std.mem.concat(gpa, u8, &.{ prefix, name });
    defer gpa.free(full);
    const name16 = std.unicode.utf8ToUtf16LeAllocZ(gpa, full) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotFound,
    };
    defer gpa.free(name16);
    var flags = fs.FILE_FLAG_OVERLAPPED;
    // SECURITY_SQOS_PRESENT and SECURITY_IDENTIFICATION, which share bits with these
    flags.FILE_ATTRIBUTE_UNPINNED = 1;
    flags.FILE_ATTRIBUTE_VIRTUAL = 1;
    for (0..20) |_| {
        const h = kernel32.CreateFileW(name16.ptr, @bitCast(generic_read_write), fs.FILE_SHARE_NONE, null, fs.OPEN_EXISTING, flags, null);
        if (h != win32.foundation.INVALID_HANDLE_VALUE) return Connection.init(h);
        switch (kernel32.GetLastError()) {
            .ERROR_PIPE_BUSY => _ = kernel32.WaitNamedPipeW(name16.ptr, 500),
            .ERROR_FILE_NOT_FOUND => return error.NotFound,
            else => return error.CannotConnect,
        }
    }
    return error.CannotConnect;
}

/// One end of a pipe, read on one thread and written on another.
pub const Connection = struct {
    handle: HANDLE,
    read_event: HANDLE,
    write_event: HANDLE,

    fn init(h: HANDLE) Error!Connection {
        errdefer _ = kernel32.CloseHandle(h);
        const r = kernel32.CreateEventW(null, 1, 0, null) orelse return error.CannotConnect;
        errdefer _ = kernel32.CloseHandle(r);
        const w = kernel32.CreateEventW(null, 1, 0, null) orelse return error.CannotConnect;
        return .{ .handle = h, .read_event = r, .write_event = w };
    }

    /// Waits for bytes and reads some into `buf`, at least one.
    pub fn read(self: Connection, buf: []u8) Error!usize {
        var ov = std.mem.zeroes(OVERLAPPED);
        ov.hEvent = self.read_event;
        const len: u32 = @intCast(@min(buf.len, 1 << 20));
        var n: u32 = 0;
        if (kernel32.ReadFile(self.handle, buf.ptr, len, null, &ov) == 0 and kernel32.GetLastError() != .ERROR_IO_PENDING) return error.Closed;
        if (kernel32.GetOverlappedResult(self.handle, &ov, &n, 1) == 0 or n == 0) return error.Closed;
        return n;
    }

    /// Writes all of `bytes`, waiting for the other end to take them.
    pub fn writeAll(self: Connection, bytes: []const u8) Error!void {
        var rest = bytes;
        while (rest.len != 0) {
            var ov = std.mem.zeroes(OVERLAPPED);
            ov.hEvent = self.write_event;
            const len: u32 = @intCast(@min(rest.len, 1 << 20));
            var n: u32 = 0;
            if (kernel32.WriteFile(self.handle, rest.ptr, len, null, &ov) == 0 and kernel32.GetLastError() != .ERROR_IO_PENDING) return error.Closed;
            if (kernel32.GetOverlappedResult(self.handle, &ov, &n, 1) == 0 or n == 0) return error.Closed;
            rest = rest[n..];
        }
    }

    /// Makes reads and writes waiting on other threads fail with `Closed`.
    pub fn cancel(self: Connection) void {
        _ = kernel32.CancelIoEx(self.handle, null);
    }

    /// The ID of the process at the other end: the client's at the server,
    /// the server's at a client.
    pub fn peerProcessId(self: Connection, of_server: bool) ?u32 {
        var id: u32 = 0;
        const ok = if (of_server) kernel32.GetNamedPipeClientProcessId(self.handle, &id) else kernel32.GetNamedPipeServerProcessId(self.handle, &id);
        return if (ok == 0) null else id;
    }

    /// Closes it, once no other thread reads or writes it.
    pub fn close(self: Connection) void {
        _ = kernel32.CloseHandle(self.handle);
        _ = kernel32.CloseHandle(self.read_event);
        _ = kernel32.CloseHandle(self.write_event);
    }
};

test {
    _ = @import("_test/pipe.zig");
}
