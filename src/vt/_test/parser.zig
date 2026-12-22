const std = @import("std");
const Parser = @import("../Parser.zig");

const testing = std.testing;

/// The actions of `bytes`, written as text: `p` and the character, `x`
/// and the control's code, `e`, `c` and `o` with the sequence's parts.
fn actions(bytes: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    var sink: Sink = .{ .out = &out };
    var p: Parser = .{};
    p.feed(bytes, &sink);
    if (sink.failed) return error.OutOfMemory;
    return out.toOwnedSlice(testing.allocator);
}

const Sink = struct {
    out: *std.ArrayList(u8),
    failed: bool = false,

    pub fn act(self: *Sink, a: Parser.Action) void {
        self.write(a) catch {
            self.failed = true;
        };
    }

    fn write(self: *Sink, a: Parser.Action) !void {
        const w = self.out;
        const gpa = testing.allocator;
        switch (a) {
            .print => |c| {
                var buf: [4]u8 = undefined;
                const n = try std.unicode.utf8Encode(c, &buf);
                try w.print(gpa, "p{s} ", .{buf[0..n]});
            },
            .execute => |c| try w.print(gpa, "x{x} ", .{c}),
            .esc => |e| try w.print(gpa, "e{c}{c} ", .{ if (e.intermediate == 0) '-' else e.intermediate, e.final }),
            .csi => |c| {
                try w.print(gpa, "c{c}", .{if (c.private == 0) '-' else c.private});
                for (c.params) |v| try w.print(gpa, "{d},", .{v});
                try w.print(gpa, "{c}{c} ", .{ if (c.intermediate == 0) '-' else c.intermediate, c.final });
            },
            .osc => |o| try w.print(gpa, "o{s} ", .{o}),
        }
    }
};

fn expectActions(bytes: []const u8, want: []const u8) !void {
    const got = try actions(bytes);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "vt parser: text and control characters" {
    try expectActions("a\r\n", "pa xd xa ");
}

test "vt parser: CSI with parameters, missing ones, a private marker and an intermediate" {
    try expectActions("\x1b[1;22H", "c-1,22,-H ");
    try expectActions("\x1b[;5H", "c-0,5,-H ");
    try expectActions("\x1b[m", "c--m ");
    try expectActions("\x1b[?1049h", "c?1049,-h ");
    try expectActions("\x1b[2 q", "c-2, q ");
    try expectActions("\x1b[38:2:1:2:3m", "c-38,2,1,2,3,-m ");
}

test "vt parser: a control character inside a CSI is carried out, the CSI goes on" {
    try expectActions("\x1b[1\r2H", "xd c-12,-H ");
}

test "vt parser: escape sequences" {
    try expectActions("\x1b7\x1b(B\x1bM", "e-7 e(B e-M ");
}

test "vt parser: OSC ended by BEL or by ESC backslash" {
    try expectActions("\x1b]0;title\x07x", "o0;title px ");
    try expectActions("\x1b]2;t\x1b\\x", "o2;t px ");
}

test "vt parser: an OSC cut by another escape sequence" {
    try expectActions("\x1b]0;t\x1b[A", "o0;t c--A ");
}

test "vt parser: DCS strings are dropped" {
    try expectActions("\x1bPq#0;2;0;0;0\x1b\\z", "pz ");
}

test "vt parser: UTF-8, a broken sequence and a lone continuation byte" {
    try expectActions("\xc3\xa9\xe2\x94\x80", "p\u{e9} p\u{2500} ");
    try expectActions("\xc3a", "p\u{fffd} pa ");
    try expectActions("\x80", "p\u{fffd} ");
}

test "vt parser: a sequence split across feeds" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var sink: Sink = .{ .out = &out };
    var p: Parser = .{};
    p.feed("\x1b[3", &sink);
    p.feed("1m\xe2\x94", &sink);
    p.feed("\x80", &sink);
    try testing.expectEqualStrings("c-31,-m p\u{2500} ", out.items);
}

test "vt parser: too many parameters drop the sequence" {
    try expectActions("\x1b[1;2;3;4;5;6;7;8;9;10;11;12;13;14;15;16;17mx", "px ");
}
