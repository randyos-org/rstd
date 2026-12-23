//! A pseudo console (ConPTY, Windows 10 1809 and later): a console with no
//! window, whose screen comes out of a pipe as the text and VT sequences
//! a terminal draws, and whose keyboard is a pipe the terminal writes the
//! keys to as VT sequences. A process started in it (`spawn`) sees a
//! console of the size given, and no window opens for it.
const std = @import("std");
const win32 = @import("win32");
const Job = @import("job.zig").Job;
const Api = @import("conpty_host.zig").Api;

const kernel32 = win32.kernel32;
const threading = win32.system.threading;
const HANDLE = win32.foundation.HANDLE;
const HPCON = win32.system.console.HPCON;

pub const Size = struct { columns: u16, rows: u16 };

/// How the console measures text: the creation flags of microsoft/terminal's
/// `src/inc/conpty-static.h` (`PSEUDOCONSOLE_GLYPH_WIDTH_*`), which its own
/// console host reads. `host` passes none and leaves it to the host.
pub const Widths = enum(u32) {
    host = 0,
    graphemes = 0x08,
    wcswidth = 0x10,
    console = 0x18,
};

pub const PseudoConsole = struct {
    /// Whose console host it is, and its calls.
    api: Api,
    handle: HPCON,
    /// The screen's text and VT sequences, to read; it ends once the console
    /// is closed.
    output: HANDLE,
    /// The keys as VT sequences, to write.
    input: HANDLE,

    /// A console of `size` on the host of `api` that measures text as
    /// `widths` says, where the host knows the flag; others ignore it.
    pub fn create(size: Size, widths: Widths, api: Api) error{CannotCreate}!PseudoConsole {
        var in_read: ?HANDLE = null;
        var in_write: ?HANDLE = null;
        if (kernel32.CreatePipe(&in_read, &in_write, null, 0) == 0) return error.CannotCreate;
        // the console keeps its own ends of the pipes
        defer _ = kernel32.CloseHandle(in_read);
        errdefer _ = kernel32.CloseHandle(in_write);
        var out_read: ?HANDLE = null;
        var out_write: ?HANDLE = null;
        if (kernel32.CreatePipe(&out_read, &out_write, null, 0) == 0) return error.CannotCreate;
        defer _ = kernel32.CloseHandle(out_write);
        errdefer _ = kernel32.CloseHandle(out_read);
        var hpc: ?HPCON = null;
        const hr = api.create(coord(size), in_read, out_write, @backingInt(widths), &hpc);
        if (hr.failed) return error.CannotCreate;
        return .{
            .api = api,
            .handle = hpc orelse return error.CannotCreate,
            .output = out_read orelse return error.CannotCreate,
            .input = in_write orelse return error.CannotCreate,
        };
    }

    /// Gives the console a new size, which its programs see.
    pub fn resize(self: PseudoConsole, size: Size) void {
        _ = self.api.resize(self.handle, coord(size));
    }

    /// Starts `command_line` in the console (`startIn`).
    pub fn spawn(self: PseudoConsole, gpa: std.mem.Allocator, command_line: []const u8, cwd: ?[]const u8, job: ?Job, env: ?[:0]const u16) SpawnError!Process {
        return startIn(self.handle, gpa, command_line, cwd, job, env);
    }

    /// Closes the console, which ends what still runs in it, then the
    /// pipes' ends. Its output is to be read until it ends meanwhile, on
    /// another thread, as closing waits for it on Windows 10.
    pub fn close(self: PseudoConsole) void {
        self.api.close(self.handle);
        _ = kernel32.CloseHandle(self.input);
        _ = kernel32.CloseHandle(self.output);
    }
};

pub const SpawnError = std.mem.Allocator.Error || error{ InvalidUtf8, CannotStart };

/// Starts `command_line`, a whole command line as `CreateProcessW` takes
/// it, in `console`, in the folder `cwd` if given, in `job` if given
/// (assigned before it runs), with the environment `env` if given (a
/// block of `environment.block`), else this process's.
pub fn startIn(console: HPCON, gpa: std.mem.Allocator, command_line: []const u8, cwd: ?[]const u8, job: ?Job, env: ?[:0]const u16) SpawnError!Process {
    const cmd16 = std.unicode.utf8ToUtf16LeAllocZ(gpa, command_line) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidUtf8,
    };
    defer gpa.free(cmd16);
    const dir16: ?[:0]u16 = if (cwd) |c| std.unicode.utf8ToUtf16LeAllocZ(gpa, c) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidUtf8,
    } else null;
    defer if (dir16) |d| gpa.free(d);

    // the attribute that puts the process in the console
    var list_size: usize = 0;
    _ = kernel32.InitializeProcThreadAttributeList(null, 1, 0, &list_size);
    const list_mem = try gpa.alignedAlloc(u8, .of(usize), list_size);
    defer gpa.free(list_mem);
    const list: threading.LPPROC_THREAD_ATTRIBUTE_LIST = @ptrCast(list_mem.ptr);
    if (kernel32.InitializeProcThreadAttributeList(list, 1, 0, &list_size) == 0) return error.CannotStart;
    defer kernel32.DeleteProcThreadAttributeList(list);
    if (kernel32.UpdateProcThreadAttribute(list, 0, threading.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, @sizeOf(HPCON), null, null) == 0) return error.CannotStart;

    var startup = std.mem.zeroes(threading.STARTUPINFOEXW);
    startup.StartupInfo.cb = @sizeOf(threading.STARTUPINFOEXW);
    // none of this process's standard handles go to the child, which takes the console's
    startup.StartupInfo.dwFlags.USESTDHANDLES = 1;
    startup.lpAttributeList = list;
    var flags: threading.PROCESS_CREATION_FLAGS = .{ .EXTENDED_STARTUPINFO_PRESENT = 1 };
    if (job != null) flags.CREATE_SUSPENDED = 1;
    if (env != null) flags.CREATE_UNICODE_ENVIRONMENT = 1;
    const env_ptr: ?*anyopaque = if (env) |e| @ptrCast(@constCast(e.ptr)) else null;
    var info = std.mem.zeroes(threading.PROCESS_INFORMATION);
    if (kernel32.CreateProcessW(null, cmd16.ptr, null, null, 0, flags, env_ptr, if (dir16) |d| d.ptr else null, &startup.StartupInfo, &info) == 0) return error.CannotStart;
    const thread = info.hThread orelse return error.CannotStart;
    defer _ = kernel32.CloseHandle(thread);
    const process = info.hProcess orelse return error.CannotStart;
    if (job) |j| {
        j.assign(process) catch {
            _ = kernel32.TerminateProcess(process, 1);
            _ = kernel32.CloseHandle(process);
            return error.CannotStart;
        };
        _ = kernel32.ResumeThread(thread);
    }
    return .{ .handle = process, .id = info.dwProcessId };
}

/// A process started in a console.
pub const Process = struct {
    handle: HANDLE,
    id: u32,

    /// Its exit code once it has ended; null while it runs.
    pub fn exitCode(self: Process) ?u32 {
        if (kernel32.WaitForSingleObject(self.handle, 0) != win32.foundation.WAIT_OBJECT_0) return null;
        var code: u32 = 0;
        if (kernel32.GetExitCodeProcess(self.handle, &code) == 0) return null;
        return code;
    }

    /// Ends it, if it still runs.
    pub fn kill(self: Process) void {
        _ = kernel32.TerminateProcess(self.handle, 1);
    }

    pub fn close(self: Process) void {
        _ = kernel32.CloseHandle(self.handle);
    }
};

fn coord(size: Size) win32.system.console.COORD {
    return .{ .X = @bitCast(size.columns), .Y = @bitCast(size.rows) };
}

test {
    _ = @import("_test/conpty.zig");
}
