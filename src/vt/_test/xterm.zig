//! Tests: xterm's sequences beyond what the Windows console sends:
//! DEC's line drawing in G0 and G1, and mouse reporting.

const std = @import("std");
const Screen = @import("../Screen.zig");
const mouse = @import("../mouse.zig");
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

test "vt xterm: the mouse modes a program sets and clears" {
    var s = try Screen.init(gpa, 8, 1, 0);
    defer s.deinit();
    try testing.expectEqual(mouse.Tracking.off, s.modes.mouse);
    s.feed("\x1b[?1002h\x1b[?1006h");
    try testing.expectEqual(mouse.Tracking.button, s.modes.mouse);
    try testing.expect(s.modes.mouse_sgr);
    // clearing another mode leaves it on
    s.feed("\x1b[?1000l");
    try testing.expectEqual(mouse.Tracking.button, s.modes.mouse);
    s.feed("\x1b[?1002l\x1b[?1006l");
    try testing.expectEqual(mouse.Tracking.off, s.modes.mouse);
    try testing.expect(!s.modes.mouse_sgr);
}

test "vt xterm: mouse reports in the first encoding and in SGR's" {
    var buf: [32]u8 = undefined;
    const press: mouse.Event = .{ .kind = .press, .button = .left, .column = 2, .row = 4 };
    try testing.expectEqualStrings("", mouse.encode(&buf, press, .off, false));
    try testing.expectEqualStrings("\x1b[M\x20\x23\x25", mouse.encode(&buf, press, .normal, false));
    try testing.expectEqualStrings("\x1b[<0;3;5M", mouse.encode(&buf, press, .normal, true));
    // a release: button 3 in the first, the button with `m` in SGR's
    var release = press;
    release.kind = .release;
    release.button = .right;
    try testing.expectEqualStrings("\x1b[M\x23\x23\x25", mouse.encode(&buf, release, .normal, false));
    try testing.expectEqualStrings("\x1b[<2;3;5m", mouse.encode(&buf, release, .normal, true));
    try testing.expectEqualStrings("", mouse.encode(&buf, release, .x10, true));
    // moves: with a button held from 1002, without one only at 1003
    const drag: mouse.Event = .{ .kind = .move, .button = .left, .column = 0, .row = 0, .ctrl = true };
    try testing.expectEqualStrings("", mouse.encode(&buf, drag, .normal, true));
    try testing.expectEqualStrings("\x1b[<48;1;1M", mouse.encode(&buf, drag, .button, true));
    const hover: mouse.Event = .{ .kind = .move, .button = .none, .column = 0, .row = 0 };
    try testing.expectEqualStrings("", mouse.encode(&buf, hover, .button, true));
    try testing.expectEqualStrings("\x1b[<35;1;1M", mouse.encode(&buf, hover, .any, true));
    // the wheel, with Shift and Alt
    const wheel: mouse.Event = .{ .kind = .press, .button = .wheel_down, .column = 9, .row = 0, .shift = true, .alt = true };
    try testing.expectEqualStrings("\x1b[<77;10;1M", mouse.encode(&buf, wheel, .normal, true));
    // the first encoding cannot say a cell past 223
    var far = press;
    far.column = 300;
    try testing.expectEqualStrings("", mouse.encode(&buf, far, .normal, false));
    try testing.expectEqualStrings("\x1b[<0;301;5M", mouse.encode(&buf, far, .normal, true));
}
