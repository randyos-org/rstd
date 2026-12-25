//! The tests' own program (`child.zig`) running a probe in a console of ours,
//! and what it left: the report it wrote and the screen. No window; it ends
//! with the test.
const std = @import("std");
const sysinfo = @import("builtin");
const win32 = @import("win32");
const Screen = @import("../../../../vt/Screen.zig");
const attributes = @import("../attributes.zig");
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
/// Whether the probes run here.
pub const available = has_child;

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

/// How the probe is built.
pub const Bits = enum { @"64", @"32" };

/// Runs probe `name` in a console of ours, sending what each of `steps`
/// has once the screen says its number.
pub fn run(name: []const u8, bits: Bits, steps: []const input.Step) !Hosted {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(folder);
    const command = try std.fmt.allocPrintSentinel(gpa, "\"{s}\" probe {s} {s}\\report", .{ if (bits == .@"32") child.path_x86 else child.path, name, folder }, 0);
    defer gpa.free(command);
    var screen = try Screen.init(gpa, columns, rows, 0);
    defer screen.deinit();
    var lock: std.Io.Mutex = .init;
    const code = try runProbe(&screen, &lock, command, steps);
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
    server: *Server,

    fn send(self: Sender) !void {
        for (self.steps, 0..) |s, i| {
            try self.waitFor(i);
            if (s.size) |size| {
                try self.server.resize(size[0], size[1]);
                try io.sleep(.fromMilliseconds(60), .awake);
            }
            for (s.send) |bytes| {
                try self.server.input(bytes);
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
            if (n % 100 == 0) for (all) |bytes| try self.server.input(bytes);
        }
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

fn runProbe(screen: *Screen, lock: *std.Io.Mutex, command: []const u8, steps: []const input.Step) !?u32 {
    const job = try Job.create();
    defer job.close();
    const server = try Server.create(gpa, .{ .io = io, .screen = screen, .lock = lock });
    defer server.destroy();
    var process = try server.spawn(gpa, command, null, job, null);
    defer process.close();
    server.release();
    const sender: Sender = .{ .screen = screen, .lock = lock, .steps = steps, .server = server };
    try sender.send();
    if (win32.kernel32.WaitForSingleObject(process.handle, 20_000) != win32.foundation.WAIT_OBJECT_0) return error.TestTimedOut;
    server.join();
    return process.exitCode();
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
