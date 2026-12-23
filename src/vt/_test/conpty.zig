//! Widths: where the pseudo console's host, Windows' own and the packaged
//! one (`build/conpty`), and the screen put text. A
//! program built for this test (`conpty_child.zig`) writes each sample
//! (`conpty_samples.zig`) on a row of its own, through `WriteConsoleW` and
//! again as UTF-8 through `WriteFile`, then a marker, and prints the column
//! its host has the marker at. The test reads what `rstd.pty` sends into a
//! `Screen` (libghostty-vt, mode 2027 on) and finds the marker there. Where
//! the two counts agree, both columns are the sample's width past the `[`;
//! where they differ, the host's column is its own count, and the marker
//! lands in the screen at libghostty-vt's (chasingdaylight/riptide#522).
//! The packaged host agrees on every sample.
const std = @import("std");
const sysinfo = @import("builtin");
const Screen = @import("../Screen.zig");
const pty = @import("../../pty/__root__.zig");
const samples = @import("conpty_samples.zig");

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

const has_child = sysinfo.target.os.tag == .windows and sysinfo.target.cpu.arch == .x86_64;
const child = if (has_child) @import("rstd_conpty_child") else struct {
    const path = "";
    const has_host = false;
};

const columns = 80;
const rows = samples.report_row + 3;
const n = samples.all.len;

/// Where each sample's marker is: the host's column and the screen's, for
/// `WriteConsoleW` (`[0]`) and `WriteFile` (`[1]`); null where not found.
const Measured = struct {
    host: [2][n]?u16 = @splat(@splat(null)),
    screen: [2][n]?u16 = @splat(@splat(null)),

    fn of(s: *const Screen) Measured {
        var m: Measured = .{};
        for (0..2) |k| {
            hostColumns(s, @intCast(samples.report_row + k), &m.host[k]);
            for (0..n) |i| m.screen[k][i] = markerColumn(s, @intCast(k * n + i));
        }
        return m;
    }

    fn expected(self: *const Measured, on: pty.Host) bool {
        for (0..2) |k| for (samples.all, 0..) |s, i| {
            if (self.host[k][i] != 1 + hostWidth(s, on) or self.screen[k][i] != 1 + s.width) return false;
        };
        return true;
    }

    fn print(self: *const Measured, on: pty.Host) void {
        std.debug.print("sample: host and screen through WriteConsoleW, then WriteFile; expected\n", .{});
        for (samples.all, 0..) |s, i| {
            std.debug.print("  {s}: {?d} {?d}, {?d} {?d}; {d} {d}\n", .{ s.name, self.host[0][i], self.screen[0][i], self.host[1][i], self.screen[1][i], 1 + hostWidth(s, on), 1 + s.width });
        }
    }
};

/// Cells of `s` as the host counts them.
fn hostWidth(s: samples.Sample, on: pty.Host) u16 {
    return switch (on) {
        .system => s.host,
        .packaged, .server => s.width,
    };
}

const Reader = struct {
    p: *pty.Pty,
    out: std.ArrayList(u8) = .empty,

    fn run(self: *Reader) void {
        var buf: [4096]u8 = undefined;
        while (true) {
            const got = self.p.read(&buf);
            if (got == 0) return;
            self.out.appendSlice(gpa, buf[0..got]) catch return;
        }
    }
};

fn markerColumn(s: *const Screen, row: u16) ?u16 {
    for (s.row(row), 0..) |c, col| {
        if (c.char == samples.marker) return @intCast(col);
    }
    return null;
}

fn hostColumns(s: *const Screen, row: u16, out: *[n]?u16) void {
    var text: [columns]u8 = undefined;
    for (s.row(row), 0..) |c, col| text[col] = if (c.char < 0x80) @intCast(c.char) else '?';
    var it = std.mem.tokenizeScalar(u8, &text, ' ');
    for (out) |*v| v.* = std.fmt.parseInt(u16, it.next() orelse return, 10) catch return;
}

fn measure(p: *pty.Pty) !Measured {
    var reader: Reader = .{ .p = p };
    defer reader.out.deinit(gpa);
    const thread = try std.Thread.spawn(.{}, Reader.run, .{&reader});
    var joined = false;
    defer if (!joined) {
        p.kill();
        p.hangUp();
        thread.join();
    };
    var cmd: std.ArrayList(u8) = .empty;
    defer cmd.deinit(gpa);
    try cmd.print(gpa, "\"{s}\"", .{child.path});
    try p.spawn(gpa, cmd.items, null, null);
    p.wait();
    try testing.expectEqual(@as(?u32, 0), p.exitCode());
    // what the host still draws of the last output
    try io.sleep(.fromMilliseconds(200), .awake);
    p.hangUp();
    thread.join();
    joined = true;

    var s = try Screen.init(gpa, columns, rows, 0);
    defer s.deinit();
    s.feed(reader.out.items);
    return .of(&s);
}

fn check(p: *pty.Pty, on: pty.Host) !void {
    try testing.expectEqual(on, p.host());
    const m = try measure(p);
    if (!m.expected(on)) {
        m.print(on);
        return error.TestUnexpectedResult;
    }
}

test "vt conpty: Windows' host's columns and the screen's, sample by sample" {
    if (!has_child) return error.SkipZigTest;
    var p = pty.Pty.openWith(.{ .columns = columns, .rows = rows }, .{ .host = .system }) catch return error.SkipZigTest;
    defer p.close();
    try check(&p, .system);
}

test "vt conpty: the packaged host's columns are the screen's on every sample" {
    if (!has_child or !child.has_host) return error.SkipZigTest;
    var p = try pty.Pty.openWith(.{ .columns = columns, .rows = rows }, .{ .host = .packaged, .host_folder = child.host_folder });
    defer p.close();
    try check(&p, .packaged);
}

test "vt conpty: rstd's own server's columns are the screen's on every sample" {
    if (!has_child) return error.SkipZigTest;
    var s = try Screen.init(gpa, columns, rows, 0);
    defer s.deinit();
    var lock: std.Io.Mutex = .init;
    var p = try pty.Pty.openWith(.{ .columns = columns, .rows = rows }, .{ .host = .server, .shared = .{ .io = io, .screen = &s, .lock = &lock } });
    var open = true;
    defer if (open) p.close();
    try p.spawn(gpa, "\"" ++ child.path ++ "\"", null, null);
    p.wait();
    try testing.expectEqual(@as(?u32, 0), p.exitCode());
    // nothing writes into the screen after it
    p.close();
    open = false;
    const m: Measured = .of(&s);
    if (!m.expected(.server)) {
        m.print(.server);
        return error.TestUnexpectedResult;
    }
}
