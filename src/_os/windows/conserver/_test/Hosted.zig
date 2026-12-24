//! The tests' own program (`child.zig`) running a probe in a console, ours
//! or that of Microsoft's packaged host, and what it left: the report it
//! wrote and the screen. No window; it ends with the test.
const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const Screen = @import("../../../../vt/Screen.zig");
const attributes = @import("../attributes.zig");
const pty = @import("../../../../pty/__root__.zig");
const Job = @import("../../job.zig").Job;
const Server = @import("../Server.zig");

const input = @import("probe/input.zig");

const Hosted = @This();
const gpa = std.testing.allocator;
const io = std.testing.io;

const has_child = sysinfo.target.os.tag == .windows and sysinfo.target.cpu.arch == .x86_64;
const child = if (has_child) @import("rstd_conserver_child") else struct {
    const path = "";
    const path_x86 = "";
};
const conpty_child = if (has_child) @import("rstd_conpty_child") else struct {
    const has_host = false;
};
/// Whether both hosts are there to compare.
pub const available = conpty_child.has_host;

pub const columns = 40;
pub const rows = 10;

/// What the probe wrote, and the screen after it: its rows, each with its
/// attributes where they change, and the cursor.
report: []u8,
screen: []u8,

pub fn deinit(self: *Hosted) void {
    gpa.free(self.report);
    gpa.free(self.screen);
}

pub const Host = enum { ours, packaged };

/// How the probe is built.
pub const Bits = enum { @"64", @"32" };

/// Runs probe `name` in a console of `host`, sending what each of `steps`
/// has once the screen says its number.
pub fn run(name: []const u8, bits: Bits, host: Host, steps: []const input.Step) !Hosted {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(folder);
    const command = try std.fmt.allocPrintSentinel(gpa, "\"{s}\" probe {s} {s}\\report", .{ if (bits == .@"32") child.path_x86 else child.path, name, folder }, 0);
    defer gpa.free(command);
    var screen = try Screen.init(gpa, columns, rows, 0);
    defer screen.deinit();
    var lock: std.Io.Mutex = .init;
    const code = switch (host) {
        .ours => try runOurs(&screen, &lock, command, steps),
        .packaged => try runPackaged(&screen, &lock, command, steps),
    };
    if (code != 0) {
        const shown = try dump(&screen);
        defer gpa.free(shown);
        std.debug.print("the probe ended with {?d}:\n{s}", .{ code, shown });
        return error.TestUnexpectedResult;
    }
    const report = try tmp.dir.readFileAlloc(io, "report", gpa, .unlimited);
    errdefer gpa.free(report);
    return .{ .report = report, .screen = try dump(&screen) };
}

/// The terminal's end of the input.
const Sender = struct {
    screen: *Screen,
    lock: *std.Io.Mutex,
    steps: []const input.Step,
    to: union(Host) { ours: *Server, packaged: *pty.Pty },

    fn send(self: Sender) !void {
        for (self.steps, 0..) |s, i| {
            try self.waitFor(i);
            if (s.size) |size| try self.resize(size);
            for (s.send) |bytes| {
                try self.give(bytes);
                try io.sleep(.fromMilliseconds(60), .awake);
            }
            if (s.again) try self.sendAgain(i + 1, s.send);
        }
    }

    /// Sends `all` again each second until the screen says step `i`.
    fn sendAgain(self: Sender, i: usize, all: []const []const u8) !void {
        for (1..1000) |n| {
            if (try self.at(i)) return;
            try io.sleep(.fromMilliseconds(10), .awake);
            if (n % 100 == 0) for (all) |bytes| try self.give(bytes);
        }
    }

    fn give(self: Sender, bytes: []const u8) !void {
        switch (self.to) {
            .ours => |server| try server.input(bytes),
            .packaged => |p| if (bytes.len != 0) try p.write(bytes),
        }
    }

    fn resize(self: Sender, size: [2]u16) !void {
        switch (self.to) {
            .ours => |server| try server.resize(size[0], size[1]),
            .packaged => |p| {
                self.lock.lockUncancelable(io);
                defer self.lock.unlock(io);
                try self.screen.resize(size[0], size[1]);
                p.resize(.{ .columns = size[0], .rows = size[1] });
            },
        }
        try io.sleep(.fromMilliseconds(60), .awake);
    }

    fn waitFor(self: Sender, i: usize) !void {
        for (0..1000) |_| {
            if (try self.at(i)) return;
            try io.sleep(.fromMilliseconds(10), .awake);
        }
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        const shown = try dump(self.screen);
        defer gpa.free(shown);
        std.debug.print("no step {d}\n{s}", .{ i, shown });
        return error.TestTimedOut;
    }

    /// Whether the screen says step `i`.
    fn at(self: Sender, i: usize) !bool {
        var buf: [16]u8 = undefined;
        const want = try std.fmt.bufPrint(&buf, "step {d};", .{i});
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        for (want, self.screen.row(0)[0..want.len]) |w, cell| if (cell.char != w) return false;
        return true;
    }
};

fn runOurs(screen: *Screen, lock: *std.Io.Mutex, command: []const u8, steps: []const input.Step) !?u32 {
    const job = try Job.create();
    defer job.close();
    const server = try Server.create(gpa, .{ .io = io, .screen = screen, .lock = lock });
    defer server.destroy();
    var process = try server.spawn(gpa, command, null, job, null);
    defer process.close();
    server.release();
    const sender: Sender = .{ .screen = screen, .lock = lock, .steps = steps, .to = .{ .ours = server } };
    try sender.send();
    if (win32.kernel32.WaitForSingleObject(process.handle, 20_000) != win32.foundation.WAIT_OBJECT_0) return error.TestTimedOut;
    server.join();
    return process.exitCode();
}

/// Reads what the packaged host sends into the screen, and answers it.
const Reader = struct {
    p: *pty.Pty,
    screen: *Screen,
    lock: *std.Io.Mutex,

    fn run(self: Reader) void {
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = self.p.read(&buf);
            if (n == 0) return;
            var replies: [Screen.max_replies]u8 = undefined;
            self.lock.lockUncancelable(io);
            self.screen.feed(buf[0..n]);
            const r = self.screen.takeReplies(&replies);
            self.lock.unlock(io);
            if (r.len != 0) self.p.write(r) catch {};
        }
    }
};

fn runPackaged(screen: *Screen, lock: *std.Io.Mutex, command: []const u8, steps: []const input.Step) !?u32 {
    if (!available) return error.SkipZigTest;
    var p = try pty.Pty.openWith(.{ .columns = columns, .rows = rows }, .{ .host = .packaged, .host_folder = conpty_child.host_folder });
    defer p.close();
    try p.spawn(gpa, command, null, null);
    const thread = try std.Thread.spawn(.{}, Reader.run, .{Reader{ .p = &p, .screen = screen, .lock = lock }});
    var joined = false;
    defer if (!joined) {
        p.kill();
        p.hangUp();
        thread.join();
    };
    const sender: Sender = .{ .screen = screen, .lock = lock, .steps = steps, .to = .{ .packaged = &p } };
    try sender.send();
    for (0..2000) |_| {
        if (p.exitCode() != null) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else return error.TestTimedOut;
    const code = p.exitCode();
    // the host sends what is left before it ends
    p.hangUp();
    thread.join();
    joined = true;
    return code;
}

fn dump(screen: *Screen) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    for (0..screen.rows) |r| {
        try out.writer.print("{d}: ", .{r});
        var last: u16 = attributes.default;
        var blanks: usize = 0;
        for (screen.row(@intCast(r))) |cell| {
            if (cell.part == .right) continue;
            const a = attributes.fromStyle(cell.style);
            if (a == last and cell.char == ' ') {
                blanks += 1;
                continue;
            }
            try out.writer.splatByteAll(' ', blanks);
            blanks = 0;
            if (a != last) try out.writer.print("<{x}>", .{a});
            last = a;
            try out.writer.print("{u}", .{cell.char});
            for (cell.joined()) |m| try out.writer.print("{u}", .{m});
        }
        try out.writer.writeByte('\n');
    }
    try out.writer.print("cursor {d},{d}\n", .{ screen.cursor.column, screen.cursor.row });
    return out.toOwnedSlice();
}
