//! Processes by their IDs, and starting one whose output and error output
//! are one pipe, or one that goes on alone.
const std = @import("std");
const rstd = @import("rstd");
const pipe = rstd.windows.pipe;
const win32 = @import("win32");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const fs = win32.storage.file_system;
const pipes = win32.system.pipes;
const HANDLE = win32.foundation.HANDLE;
const kernel32 = win32.kernel32;
const threading = win32.system.threading;

/// Whether the process `pid` runs: false where no process has that ID or
/// the one that had it has ended; true where it runs but cannot be opened
/// (another user's, a protected one).
pub fn isRunning(pid: u32) bool {
    const access: threading.PROCESS_ACCESS_RIGHTS = .{ .QUERY_LIMITED_INFORMATION = 1, .SYNCHRONIZE = 1 };
    const h = kernel32.OpenProcess(access, 0, pid) orelse return kernel32.GetLastError() == win32.foundation.ERROR_ACCESS_DENIED;
    defer _ = kernel32.CloseHandle(h);
    // signaled once it has ended
    return kernel32.WaitForSingleObject(h, 0) != win32.foundation.WAIT_OBJECT_0;
}

/// The path of the program that `pid` runs, in `gpa`; null where it has ended
/// or cannot be asked.
pub fn programOf(gpa: Allocator, pid: u32) Allocator.Error!?[]u8 {
    const h = kernel32.OpenProcess(.{ .QUERY_LIMITED_INFORMATION = 1 }, 0, pid) orelse return null;
    defer _ = kernel32.CloseHandle(h);
    var buf: [1024:0]u16 = undefined;
    var n: u32 = buf.len;
    if (kernel32.QueryFullProcessImageNameW(h, .WIN32, @ptrCast(&buf), &n) == 0) return null;
    return try std.unicode.wtf16LeToWtf8Alloc(gpa, buf[0..n]);
}

/// Held while this process's standard handles are another's.
var standard_mutex: Io.Mutex = .init;

/// Starts a process whose standard output and error are one pipe, so that
/// what it writes to either comes in the order it writes it. The child's
/// `stdout` is the read end and its `stderr` is null; the `stdout` and
/// `stderr` of `options` do not count. `std.process.spawn` makes a pipe for
/// each and cannot take one, so this process's own standard output and
/// error are the pipe while it starts: nothing else is to write to them,
/// or to start a process that inherits them, meanwhile.
pub fn spawnTogether(gpa: Allocator, io: Io, options: std.process.SpawnOptions) std.process.SpawnError!std.process.Child {
    const ends = try onePipe(io);
    errdefer _ = kernel32.CloseHandle(ends.read);
    defer _ = kernel32.CloseHandle(ends.write);
    // `spawn` lets these be inherited by this child alone
    const inherited = try std.mem.concat(gpa, Io.File, &.{ options.inherit_files, &.{.{ .handle = ends.write, .flags = .{ .nonblocking = false } }} });
    defer gpa.free(inherited);
    var o = options;
    o.inherit_files = inherited;
    o.stdout = .inherit;
    o.stderr = .inherit;

    try standard_mutex.lock(io);
    defer standard_mutex.unlock(io);
    const out = kernel32.GetStdHandle(.OUTPUT_HANDLE);
    const err = kernel32.GetStdHandle(.ERROR_HANDLE);
    _ = kernel32.SetStdHandle(.OUTPUT_HANDLE, ends.write);
    _ = kernel32.SetStdHandle(.ERROR_HANDLE, ends.write);
    defer {
        _ = kernel32.SetStdHandle(.OUTPUT_HANDLE, out);
        _ = kernel32.SetStdHandle(.ERROR_HANDLE, err);
    }
    var child = try std.process.spawn(io, o);
    child.stdout = .{ .handle = ends.read, .flags = .{ .nonblocking = true } };
    return child;
}

/// How much a pipe of `onePipe` holds before a write waits, in bytes.
pub const pipe_size = 1 << 16;

/// The two ends of a pipe, for the caller to close.
pub const PipeEnds = struct { read: HANDLE, write: HANDLE };

/// A pipe whose read end is overlapped, as `Io` reads a child's, and whose
/// write end is not: one with a name, since `CreatePipe` makes none like
/// it. Neither end is inherited.
pub fn onePipe(io: Io) error{SystemResources}!PipeEnds {
    var bytes: [16]u8 = undefined;
    io.random(&bytes);
    var name_buf: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, pipe.prefix ++ "rstd-output-{x}", .{bytes}) catch return error.SystemResources;
    var name16: [64:0]u16 = undefined;
    for (name, name16[0..name.len]) |c, *d| d.* = c;
    name16[name.len] = 0;

    var open = fs.PIPE_ACCESS_INBOUND;
    open.FILE_FLAG_OVERLAPPED = 1;
    // the first instance of the name, or none
    open.FILE_ATTRIBUTE_PINNED = 1;
    var mode = pipes.PIPE_REJECT_REMOTE_CLIENTS;
    mode.NOWAIT = 0;
    const read = kernel32.CreateNamedPipeW(&name16, open, mode, 1, pipe_size, pipe_size, 0, null);
    if (read == win32.foundation.INVALID_HANDLE_VALUE) return error.SystemResources;
    const generic_write: u32 = 0x40000000;
    const write = kernel32.CreateFileW(&name16, @bitCast(generic_write), fs.FILE_SHARE_NONE, null, fs.OPEN_EXISTING, .{}, null);
    if (write == win32.foundation.INVALID_HANDLE_VALUE) {
        _ = kernel32.CloseHandle(read);
        return error.SystemResources;
    }
    return .{ .read = read, .write = write };
}

pub const StartError = Allocator.Error || error{
    /// The command line or the folder is not valid UTF-8.
    InvalidText,
    CannotStart,
};

/// Starts `command_line` (as `CreateProcessW` takes it) in the folder `cwd`
/// as a process that goes on when this one ends: it has no console, not one
/// without a window either, inherits no handles, and is in the jobs this one
/// is in, whose limits hold for it (`job.endsWithJob`). Its ID.
pub fn startAlone(gpa: Allocator, command_line: []const u8, cwd: ?[]const u8) StartError!u32 {
    const line = try wide(gpa, command_line);
    defer gpa.free(line);
    const dir: ?[:0]u16 = if (cwd) |c| try wide(gpa, c) else null;
    defer if (dir) |d| gpa.free(d);
    var startup = std.mem.zeroes(threading.STARTUPINFOW);
    startup.cb = @sizeOf(threading.STARTUPINFOW);
    var info = std.mem.zeroes(threading.PROCESS_INFORMATION);
    if (kernel32.CreateProcessW(null, line.ptr, null, null, 0, .{ .DETACHED_PROCESS = 1 }, null, if (dir) |d| d.ptr else null, &startup, &info) == 0) return error.CannotStart;
    _ = kernel32.CloseHandle(info.hThread);
    _ = kernel32.CloseHandle(info.hProcess);
    return info.dwProcessId;
}

fn wide(gpa: Allocator, text: []const u8) StartError![:0]u16 {
    return std.unicode.utf8ToUtf16LeAllocZ(gpa, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidText,
    };
}

test {
    _ = @import("_test/process.zig");
}
