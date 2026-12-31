//! `rstd.pty` on Windows: a pseudo console (`conpty.zig`), or rstd's own
//! console server (`conserver`), and a job (`job.zig`) that ends what its
//! program starts.
const std = @import("std");
const win32 = @import("win32");
const pty = @import("../../pty/__root__.zig");
const pc = @import("conpty.zig");
const environment = @import("environment.zig");
const Job = @import("job.zig").Job;
const ghostty = @import("../../vt/ghostty.zig");
/// Its screen is libghostty-vt's, so it is missing where that is.
const Server = if (ghostty.available) @import("conserver/Server.zig") else @import("conserver/Missing.zig");

const kernel32 = win32.kernel32;
const Allocator = std.mem.Allocator;

const Console = union(enum) { pipes: pc.PseudoConsole, server: *Server };

pub const Pty = struct {
    console: Console,
    job: Job,
    process: ?pc.Process = null,
    hung_up: bool = false,

    pub fn open(size: pty.Size) pty.OpenError!Pty {
        return openWith(size, .{});
    }

    pub fn openWith(size: pty.Size, options: pty.Options) pty.OpenError!Pty {
        if (options.host == .server) return openServer(size, options.shared orelse return error.CannotOpen);
        const job = Job.create() catch return error.CannotOpen;
        errdefer job.close();
        const widths: pc.Widths = switch (options.widths) {
            .host => .host,
            .graphemes => .graphemes,
            .wcswidth => .wcswidth,
            .console => .console,
        };
        const console = pc.PseudoConsole.create(.{ .columns = size.columns, .rows = size.rows }, widths) catch return error.CannotOpen;
        return .{ .console = .{ .pipes = console }, .job = job };
    }

    fn openServer(size: pty.Size, shared: pty.Shared) pty.OpenError!Pty {
        if (!ghostty.available) return error.CannotOpen;
        const gpa = shared.screen.gpa;
        const job = Job.create() catch return error.CannotOpen;
        errdefer job.close();
        const server = Server.create(gpa, shared) catch return error.CannotOpen;
        errdefer server.destroy();
        server.resize(size.columns, size.rows) catch return error.CannotOpen;
        return .{ .console = .{ .server = server }, .job = job };
    }

    /// The console host in use.
    pub fn host(self: *const Pty) pty.Host {
        return switch (self.console) {
            .pipes => .system,
            .server => .server,
        };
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
        const started = switch (self.console) {
            .pipes => |c| c.spawn(gpa, command_line, cwd, self.job, block),
            .server => |s| s.spawn(gpa, command_line, cwd, self.job, block),
        };
        self.process = started catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidUtf8 => return error.InvalidText,
            error.CannotStart => return error.CannotStart,
        };
        // it ends with the last program
        if (self.console == .server) self.console.server.release();
    }

    pub fn read(self: *const Pty, buf: []u8) usize {
        if (self.console == .server) return 0;
        var n: u32 = 0;
        const len: u32 = @intCast(@min(buf.len, std.math.maxInt(u32)));
        if (kernel32.ReadFile(self.console.pipes.output, buf.ptr, len, &n, null) == 0) return 0;
        return n;
    }

    pub fn write(self: *const Pty, bytes: []const u8) pty.WriteError!void {
        if (self.console == .server) return self.console.server.input(bytes) catch error.Closed;
        var rest = bytes;
        while (rest.len != 0) {
            var n: u32 = 0;
            const chunk: u32 = @intCast(@min(rest.len, 1 << 16));
            if (kernel32.WriteFile(self.console.pipes.input, rest.ptr, chunk, &n, null) == 0 or n == 0) return error.Closed;
            rest = rest[n..];
        }
    }

    pub fn resize(self: *const Pty, size: pty.Size) void {
        if (self.hung_up) return;
        switch (self.console) {
            .pipes => |c| c.resize(.{ .columns = size.columns, .rows = size.rows }),
            // with no memory it stays as it was
            .server => |s| s.resize(size.columns, size.rows) catch {},
        }
    }

    pub fn wait(self: *const Pty) void {
        const p = self.process orelse return;
        _ = kernel32.WaitForSingleObject(p.handle, std.math.maxInt(u32));
    }

    pub fn exitCode(self: *const Pty) ?u32 {
        const p = self.process orelse return null;
        return p.exitCode();
    }

    /// The IDs of the program, first if it still runs, and of those it
    /// started that do.
    pub fn programs(self: *const Pty, gpa: Allocator) (Allocator.Error || error{CannotQuery})![]u32 {
        const ids = try self.job.processIds(gpa);
        if (self.process) |p| if (std.mem.findScalar(u32, ids, p.id)) |i| std.mem.swap(u32, &ids[0], &ids[i]);
        return ids;
    }

    /// Whether one of them waits for a key; until `close`.
    pub fn reading(self: *const Pty) pty.Reading {
        return switch (self.console) {
            .pipes => .unknown,
            .server => |s| s.reading(),
        };
    }

    pub fn kill(self: *const Pty) void {
        self.job.terminate(1);
    }

    pub fn hangUp(self: *Pty) void {
        if (self.hung_up) return;
        self.hung_up = true;
        switch (self.console) {
            .pipes => |c| kernel32.ClosePseudoConsole(c.handle),
            .server => |s| {
                s.release();
                s.hangUp();
            },
        }
    }

    pub fn close(self: *Pty) void {
        self.kill();
        self.hangUp();
        switch (self.console) {
            .pipes => |c| {
                _ = kernel32.CloseHandle(c.input);
                _ = kernel32.CloseHandle(c.output);
            },
            .server => |s| s.destroy(),
        }
        self.job.close();
        if (self.process) |p| p.close();
        self.process = null;
    }
};
