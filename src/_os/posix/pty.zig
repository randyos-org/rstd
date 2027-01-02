//! `rstd.pty` on Linux and macOS: the system's pseudo terminal (on Linux
//! `/dev/ptmx`, unlocked and named by its ioctls; on macOS `posix_openpt`,
//! `grantpt`, `unlockpt` and `ptsname`), sized by `TIOCSWINSZ`, and a
//! program started by `/bin/sh -c` in a session of its own (`setsid`), the
//! terminal its controlling terminal (`TIOCSCTTY`) and standard streams.
//! Compile-checked for x86_64-linux-gnu and aarch64-macos; not yet run.
const std = @import("std");
const rstd = @import("rstd");
const sysinfo = @import("builtin");
const pty = rstd.pty;

const posix = std.posix;
const system = posix.system;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

const is_linux = sysinfo.target.os.tag == .linux;
/// Whether the calls go through libc (macOS always, Linux when linked).
const libc = system == std.c;

/// The terminal ioctls: Linux's from std; macOS's from its `sys/ttycom.h`
/// (`_IOW('t', 103, struct winsize)` and `_IO('t', 97)`), which std lacks.
const T = if (is_linux) posix.T else struct {
    const IOCSWINSZ: u32 = 0x80087467;
    const IOCSCTTY: u32 = 0x20007461;
};

extern "c" fn posix_openpt(flags: c_int) c_int;
extern "c" fn grantpt(fd: c_int) c_int;
extern "c" fn unlockpt(fd: c_int) c_int;
extern "c" fn ptsname(fd: c_int) ?[*:0]const u8;

pub const Pty = struct {
    master: posix.fd_t,
    /// The terminal's other end, which the program opens.
    name: [64:0]u8,
    pid: ?posix.pid_t = null,
    /// The exit code once known, else -1.
    status: std.atomic.Value(i64) = .init(-1),
    hung_up: bool = false,

    /// The widths are the terminal's matter here, and there is no host to choose.
    pub fn openWith(size: pty.Size, options: pty.Options) pty.OpenError!Pty {
        if (options.host == .server) return error.CannotOpen;
        return open(size);
    }

    pub fn host(_: *const Pty) pty.Host {
        return .system;
    }

    pub fn open(size: pty.Size) pty.OpenError!Pty {
        var self: Pty = .{ .master = -1, .name = @splat(0) };
        if (is_linux) {
            self.master = openFile("/dev/ptmx", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }) orelse return error.CannotOpen;
            errdefer closeFd(self.master);
            var unlock: c_int = 0;
            if (!ioctl(self.master, T.IOCSPTLCK, @intFromPtr(&unlock))) return error.CannotOpen;
            var n: c_uint = 0;
            if (!ioctl(self.master, T.IOCGPTN, @intFromPtr(&n))) return error.CannotOpen;
            _ = std.fmt.bufPrint(&self.name, "/dev/pts/{d}", .{n}) catch return error.CannotOpen;
        } else {
            const flags: posix.O = .{ .ACCMODE = .RDWR, .NOCTTY = true };
            const fd = posix_openpt(@bitCast(@as(u32, @bitCast(flags))));
            if (fd < 0) return error.CannotOpen;
            self.master = fd;
            errdefer closeFd(self.master);
            if (std.c.fcntl(fd, posix.F.SETFD, @as(c_int, posix.FD_CLOEXEC)) < 0) return error.CannotOpen;
            if (grantpt(fd) != 0 or unlockpt(fd) != 0) return error.CannotOpen;
            const name = ptsname(fd) orelse return error.CannotOpen;
            const s = std.mem.span(name);
            if (s.len >= self.name.len) return error.CannotOpen;
            @memcpy(self.name[0..s.len], s);
        }
        self.resize(size);
        return self;
    }

    /// Runs `command_line` by `/bin/sh -c` in the folder `cwd` if given,
    /// with `env` if given, else this process's environment (none on Linux
    /// without libc).
    pub fn spawn(self: *Pty, gpa: Allocator, command_line: []const u8, cwd: ?[]const u8, env: ?pty.Env) pty.SpawnError!void {
        if (self.pid != null) return error.AlreadyStarted;
        // everything the child needs is made before the fork
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const cmd = try arena.dupeSentinel(u8, command_line, 0);
        if (std.mem.findScalar(u8, command_line, 0) != null) return error.InvalidText;
        const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", cmd.ptr };
        const dir: ?[:0]u8 = if (cwd) |d| try arena.dupeSentinel(u8, d, 0) else null;
        const envp: [*:null]const ?[*:0]const u8 = if (env) |e| blk: {
            var map = try e.base.clone(arena);
            for (e.changes) |c| {
                if (c.name.len == 0 or std.mem.findScalar(u8, c.name, '=') != null) return error.InvalidName;
                try map.put(c.name, c.value);
            }
            const block = try map.createPosixBlock(arena, .{});
            break :blk block.slice.ptr;
        } else if (libc) @ptrCast(std.c.environ) else &[_:null]?[*:0]const u8{};

        const rc = system.fork();
        if (posix.errno(rc) != .SUCCESS) return error.CannotStart;
        if (rc == 0) child(self.name[0.. :0], dir, &argv, envp);
        self.pid = @intCast(rc);
    }

    /// The child's side of `spawn`: no allocation, no return.
    fn child(name: [:0]const u8, dir: ?[:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) noreturn {
        _ = system.setsid();
        const fd = openFile(name, .{ .ACCMODE = .RDWR }) orelse exitChild();
        _ = ioctl(fd, T.IOCSCTTY, 0);
        for ([_]posix.fd_t{ 0, 1, 2 }) |std_fd| _ = system.dup2(fd, std_fd);
        if (fd > 2) closeFd(fd);
        if (dir) |d| _ = system.chdir(d.ptr);
        _ = system.execve("/bin/sh", argv, envp);
        exitChild();
    }

    pub fn read(self: *const Pty, buf: []u8) usize {
        while (true) {
            const rc = system.read(self.master, buf.ptr, buf.len);
            switch (posix.errno(rc)) {
                .SUCCESS => return @intCast(rc),
                .INTR => continue,
                // EIO once no one has the terminal open any more
                else => return 0,
            }
        }
    }

    pub fn write(self: *const Pty, bytes: []const u8) pty.WriteError!void {
        var rest = bytes;
        while (rest.len != 0) {
            const rc = system.write(self.master, rest.ptr, rest.len);
            switch (posix.errno(rc)) {
                .SUCCESS => rest = rest[@intCast(rc)..],
                .INTR => continue,
                else => return error.Closed,
            }
        }
    }

    pub fn resize(self: *const Pty, size: pty.Size) void {
        if (self.hung_up) return;
        const ws: posix.winsize = .{ .row = size.rows, .col = size.columns, .xpixel = 0, .ypixel = 0 };
        _ = ioctl(self.master, T.IOCSWINSZ, @intFromPtr(&ws));
    }

    pub fn wait(self: *Pty) void {
        while (self.reap(0) == .running) {}
    }

    pub fn exitCode(self: *Pty) ?u32 {
        if (self.reap(posix.W.NOHANG) == .running) return null;
        const s = self.status.load(.acquire);
        return if (s < 0) null else @intCast(s);
    }

    const Reaped = enum { running, ended };

    fn reap(self: *Pty, flags: u32) Reaped {
        const pid = self.pid orelse return .ended;
        if (self.status.load(.acquire) >= 0) return .ended;
        var status: c_int = 0;
        const rc = if (libc) std.c.waitpid(pid, &status, @intCast(flags)) else linux.waitpid(pid, &status, flags);
        switch (posix.errno(rc)) {
            .SUCCESS => {},
            .INTR => return .running,
            // reaped by another call
            else => return .ended,
        }
        if (rc == 0) return .running;
        const s: u32 = @bitCast(status);
        const code: i64 = if (posix.W.IFEXITED(s)) posix.W.EXITSTATUS(s) else 128 + @as(i64, @backingInt(posix.W.TERMSIG(s)));
        self.status.store(code, .release);
        return .ended;
    }

    pub fn kill(self: *const Pty) void {
        const pid = self.pid orelse return;
        // the session's group: the shell and what it started in it
        _ = system.kill(-pid, .KILL);
    }

    pub fn hangUp(self: *Pty) void {
        if (self.hung_up) return;
        self.hung_up = true;
        if (self.pid) |pid| _ = system.kill(-pid, .HUP);
    }

    pub fn close(self: *Pty) void {
        self.kill();
        self.hangUp();
        closeFd(self.master);
        self.wait();
        self.pid = null;
    }
};

fn openFile(path: [*:0]const u8, flags: posix.O) ?posix.fd_t {
    const rc = if (libc) std.c.open(path, flags, @as(c_uint, 0)) else linux.open(path, flags, 0);
    if (posix.errno(rc) != .SUCCESS) return null;
    return @intCast(rc);
}

fn closeFd(fd: posix.fd_t) void {
    _ = system.close(fd);
}

fn ioctl(fd: posix.fd_t, request: u32, arg: usize) bool {
    const rc = if (libc) std.c.ioctl(fd, @bitCast(request), arg) else linux.ioctl(fd, request, arg);
    return posix.errno(rc) == .SUCCESS;
}

fn exitChild() noreturn {
    if (libc) std.c._exit(127) else linux.exit(127);
}
