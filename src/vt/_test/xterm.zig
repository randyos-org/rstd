//! Tests: xterm's sequences beyond what the Windows console sends:
//! DEC's line drawing in G0 and G1 (mouse reporting is `encode.zig`'s).

const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const util = @import("util.zig");

const testing = std.testing;
const gpa = testing.allocator;
const expectText = util.expectText;

test "vt xterm: DEC line drawing in G0, then back to ASCII" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    s.feed("\x1b(0lqqk\x1b(B lq");
    try expectText(&s, "┌──┐ lq|");
}

test "vt xterm: G1 shifted in and out, and kept with the cursor" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    s.feed("\x1b)0x\x0ex\x0fx");
    try expectText(&s, "x│x|");
    // DECSC keeps the sets; a reset forgets them
    s.feed("\x1b(0\x1b7\x1b(B\x1b8q");
    try expectText(&s, "x│x─|");
    s.feed("\x1bcq");
    try expectText(&s, "q|");
}
