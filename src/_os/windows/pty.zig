//! `rstd.pty` on Windows: a pseudo console (`pseudoconsole.zig`) and a job
//! (`job.zig`) that ends what its program starts.
const std = @import("std");
const win32 = @import("win32");
const pty = @import("../../pty/__root__.zig");
const pc = @import("pseudoconsole.zig");
const Api = @import("conpty.zig").Api;
const environment = @import("environment.zig");
const Job = @import("job.zig").Job;

const kernel32 = win32.kernel32;
const Allocator = std.mem.Allocator;

pub const Pty = struct {
    console: pc.PseudoConsole,
    job: Job,
    process: ?pc.Process = null,
    hung_up: bool = false,

    pub fn open(size: pty.Size) pty.OpenError!Pty {
        return openWith(size, .{});
    }

    pub fn openWith(size: pty.Size, options: pty.Options) pty.OpenError!Pty {
        const api: Api = switch (options.host orelse .packaged) {
            .packaged => Api.packaged(options.host_folder) orelse if (options.host == null) .system else return error.CannotOpen,
            .system => .system,
        };
        const job = Job.create() catch return error.CannotOpen;
        errdefer job.close();
        const widths: pc.Widths = switch (options.widths) {
            .host => .host,
            .graphemes => .graphemes,
            .wcswidth => .wcswidth,
            .console => .console,
        };
        const console = pc.PseudoConsole.create(.{ .columns = size.columns, .rows = size.rows }, widths, api) catch return error.CannotOpen;
        return .{ .console = console, .job = job };
    }

    /// The console host in use.
    pub fn host(self: *const Pty) pty.Host {
        return self.console.api.host;
    }

    /// Starts `command_line` (as `CreateProcessW` takes it) in the folder
    /// `cwd` if given, with `env` if given, else this process's environment.
    pub fn spawn(self: *Pty, gpa: Allocator, command_line: []const u8, cwd: ?[]const u8, env: ?pty.Env) pty.SpawnError!void {
        if (self.process != null) return error.AlreadyStarted;
        const block: ?[:0]u16 = if (env) |e| environment.block(gpa, e.base, e.changes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidWtf8 => return error.InvalidText,
            error.InvalidName => return error.InvalidName,
        } else null;
        defer if (block) |b| gpa.free(b);
        self.process = self.console.spawn(gpa, command_line, cwd, self.job, block) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidUtf8 => return error.InvalidText,
            error.CannotStart => return error.CannotStart,
        };
    }

    pub fn read(self: *const Pty, buf: []u8) usize {
        var n: u32 = 0;
        const len: u32 = @intCast(@min(buf.len, std.math.maxInt(u32)));
        if (kernel32.ReadFile(self.console.output, buf.ptr, len, &n, null) == 0) return 0;
        return n;
    }

    pub fn write(self: *const Pty, bytes: []const u8) pty.WriteError!void {
        var rest = bytes;
        while (rest.len != 0) {
            var n: u32 = 0;
            const chunk: u32 = @intCast(@min(rest.len, 1 << 16));
            if (kernel32.WriteFile(self.console.input, rest.ptr, chunk, &n, null) == 0 or n == 0) return error.Closed;
            rest = rest[n..];
        }
    }

    pub fn resize(self: *const Pty, size: pty.Size) void {
        if (!self.hung_up) self.console.resize(.{ .columns = size.columns, .rows = size.rows });
    }

    pub fn wait(self: *const Pty) void {
        const p = self.process orelse return;
        _ = kernel32.WaitForSingleObject(p.handle, std.math.maxInt(u32));
    }

    pub fn exitCode(self: *const Pty) ?u32 {
        const p = self.process orelse return null;
        return p.exitCode();
    }

    pub fn kill(self: *const Pty) void {
        self.job.terminate(1);
    }

    pub fn hangUp(self: *Pty) void {
        if (self.hung_up) return;
        self.hung_up = true;
        self.console.api.close(self.console.handle);
    }

    pub fn close(self: *Pty) void {
        self.kill();
        self.hangUp();
        self.job.close();
        _ = kernel32.CloseHandle(self.console.input);
        _ = kernel32.CloseHandle(self.console.output);
        if (self.process) |p| p.close();
        self.process = null;
    }
};
