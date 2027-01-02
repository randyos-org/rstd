//! A console's input without a console: records, their order and joining,
//! and what reads of text take.
const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const Console = @import("../Console.zig");
const Decoder = @import("../Decoder.zig");
const Input = @import("../Input.zig");
const reads = @import("../reads.zig");
const record = @import("../record.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

const Fixture = struct {
    screen: Screen,
    in: Input,
    keys: Decoder = .{},

    fn init(self: *Fixture) !void {
        self.* = .{ .screen = try Screen.init(gpa, 20, 5, 0), .in = undefined };
        self.in = .{ .gpa = gpa, .screen = &self.screen, .page = 65001, .modes = .{ .line = false, .echo = false } };
    }

    fn deinit(self: *Fixture) void {
        self.in.deinit();
        self.keys.deinit(gpa);
        self.screen.deinit();
    }

    fn expectText(self: *Fixture, want: []const u8) !void {
        var out: [256]u8 = undefined;
        const n = self.in.readText(&out, false) orelse 0;
        try std.testing.expectEqualStrings(want, out[0..n]);
    }
};

test "conserver input: text typed is text read" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.keys.feed(&f.in, "ab\u{E9}\r");
    try f.expectText("ab\u{E9}\r");
    var none: [4]u8 = undefined;
    try expectEqual(null, f.in.readText(&none, false));
    // the keys that type nothing are passed over
    try f.keys.feed(&f.in, "x\x1b[Ay");
    try f.expectText("xy");
    try expectEqual(0, f.in.waiting().len);
}

test "conserver input: a character in more bytes than there is room for" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.keys.feed(&f.in, "\u{20AC}b");
    var one: [1]u8 = undefined;
    for ("\u{20AC}b") |want| {
        try expectEqual(1, f.in.readText(&one, false));
        try expectEqual(want, one[0]);
    }
}

test "conserver input: Ctrl+C is an event where it is processed" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.keys.feed(&f.in, "\x03");
    try expect(f.in.events.c);
    try f.expectText("");
    f.in.events = .{};
    f.in.modes.processed = false;
    try f.keys.feed(&f.in, "\x03");
    try expect(!f.in.events.c);
    try f.expectText("\x03");
}

test "conserver input: Ctrl+S stops the output until a key" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.in.modes.line = true;
    try f.keys.feed(&f.in, "\x13");
    try expect(f.in.suspended);
    try f.keys.feed(&f.in, "qr");
    try expect(!f.in.suspended);
    try f.expectText("r");
}

test "conserver input: records in many small reads" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var one: [1]record.Record = undefined;
    for (0..2000) |i| {
        const unit: u16 = @intCast('a' + i % 26);
        _ = try f.in.write(&.{ record.key(true, 0, 0, unit, 0), record.key(false, 0, 0, unit, 0) });
        try expectEqual(1, try f.in.read(&one, .{}));
    }
    try expectEqual(2000, f.in.waiting().len);
    while (try f.in.read(&one, .{}) != 0) {}
    try expectEqual(0, f.in.records.items.len);
}

test "conserver input: a sequence in pieces, and an escape alone" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    f.in.modes.vt = true;
    try f.keys.feed(&f.in, "\x1b[1;");
    try f.expectText("");
    try f.keys.feed(&f.in, "5C\x1b");
    try f.expectText("\x1b[1;5C\x1b");
}

test "conserver input: Alt with a key whose sequence starts another" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    for ("[OP]X\x7F") |byte| {
        try f.keys.feed(&f.in, &.{ 0x1B, byte });
        const unit = if (byte == 0x7F) 0x08 else byte;
        const k = for (f.in.waiting()) |r| {
            if (r.Event.KeyEvent.uChar.UnicodeChar == unit) break r.Event.KeyEvent;
        } else return error.TestUnexpectedResult;
        try expect(k.dwControlKeyState & record.left_alt != 0);
        f.in.flush();
    }
}

test "conserver input: a program that puts its modes back leaves the mouse to the terminal" {
    var screen = try Screen.init(gpa, 20, 5, 0);
    defer screen.deinit();
    var console: Console = .init(gpa, &screen);
    defer console.deinit(gpa);
    const before = reads.mode(&console);
    try expectEqual(.success, reads.setMode(&console, 0));
    try expectEqual(.success, reads.setMode(&console, before));
    try expectEqual(.off, screen.modes.mouse);
    // quick edit given up for it
    try expectEqual(.success, reads.setMode(&console, 0x90));
    try expectEqual(.any, screen.modes.mouse);
}
