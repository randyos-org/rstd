//! Tests: the bytes keys and the mouse send a program, as libghostty-vt's
//! encoders make them from the modes the program set.

const std = @import("std");
const Screen = @import("../Screen.zig");
const keys = @import("../keys.zig");
const mouse = @import("../mouse.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn expectKey(s: *Screen, want: []const u8, ev: keys.Event) !void {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(want, s.encodeKey(&buf, ev));
}

fn expectMouse(s: *Screen, want: []const u8, ev: mouse.Event) !void {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(want, s.encodeMouse(&buf, ev));
}

test "vt keys: arrows follow the cursor key mode, modifiers go in a parameter" {
    var s = try Screen.init(gpa, 8, 2, 0);
    defer s.deinit();
    try expectKey(&s, "\x1b[A", .{ .key = .arrow_up });
    try expectKey(&s, "\x1b[1;5C", .{ .key = .arrow_right, .mods = .{ .ctrl = true } });
    try expectKey(&s, "\x1b[3~", .{ .key = .delete });
    try expectKey(&s, "\x1b[15;2~", .{ .key = .f5, .mods = .{ .shift = true } });
    try expectKey(&s, "\x1bOP", .{ .key = .f1 });
    try expectKey(&s, "\x7f", .{ .key = .backspace });
    try expectKey(&s, "\x1b[Z", .{ .key = .tab, .mods = .{ .shift = true } });
    try expectKey(&s, "\r", .{ .key = .enter });
    s.feed("\x1b[?1h");
    try expectKey(&s, "\x1bOA", .{ .key = .arrow_up });
    // a release sends nothing without the Kitty protocol
    try expectKey(&s, "", .{ .key = .arrow_up, .action = .release });
}

test "vt keys: Ctrl and Alt with a character, and text" {
    var s = try Screen.init(gpa, 8, 2, 0);
    defer s.deinit();
    try expectKey(&s, "\x03", .{ .key = .c, .mods = .{ .ctrl = true }, .text = "c", .unshifted = 'c' });
    try expectKey(&s, "\x1bx", .{ .key = .x, .mods = .{ .alt = true }, .text = "x", .unshifted = 'x' });
    try expectKey(&s, "\u{e9}", .{ .key = .unidentified, .text = "\u{e9}" });
}

test "vt keys: modifyOtherKeys and the Kitty keyboard protocol, as the program asks" {
    var s = try Screen.init(gpa, 8, 2, 0);
    defer s.deinit();
    const ctrl_1: keys.Event = .{ .key = .digit_1, .mods = .{ .ctrl = true }, .text = "1", .unshifted = '1' };
    const ctrl_c: keys.Event = .{ .key = .c, .mods = .{ .ctrl = true }, .text = "c", .unshifted = 'c' };
    try expectKey(&s, "1", ctrl_1);
    // a key Ctrl makes no control character of, as Kitty and Ghostty send it
    try expectKey(&s, "\x1b[105;5u", .{ .key = .i, .mods = .{ .ctrl = true }, .text = "i", .unshifted = 'i' });
    s.feed("\x1b[>4;2m");
    try testing.expect(s.modes.modify_other_keys);
    try expectKey(&s, "\x1b[27;5;49~", ctrl_1);
    s.feed("\x1b[>4m\x1b[>1u");
    try testing.expectEqual(@as(u8, 1), s.modes.kitty_keys);
    try expectKey(&s, "\x1b[99;5u", ctrl_c);
    s.feed("\x1b[<u");
    try testing.expectEqual(@as(u8, 0), s.modes.kitty_keys);
    try expectKey(&s, "\x03", ctrl_c);
}

test "vt keys: Windows' key records only when the host and the program both ask" {
    var s = try Screen.init(gpa, 8, 2, 0);
    defer s.deinit();
    const a: keys.Event = .{ .key = .a, .text = "a", .unshifted = 'a' };
    s.feed("\x1b[?9001h");
    try testing.expect(s.modes.win32_input);
    try expectKey(&s, "a", a);
    s.win32_keys = .asked;
    var buf: [128]u8 = undefined;
    const got = s.encodeKey(&buf, a);
    // CSI Vk ; Sc ; Uc ; Kd ; Cs ; Rc _ for VK_A (65), typing 'a' (97), down
    try testing.expect(std.mem.startsWith(u8, got, "\x1b[65;"));
    try testing.expect(std.mem.endsWith(u8, got, "_"));
    try testing.expect(std.mem.find(u8, got, ";97;1;") != null);
    s.feed("\x1b[?9001l");
    try expectKey(&s, "a", a);
}

test "vt keys: Windows' records with the codes its messages gave" {
    var s = try Screen.init(gpa, 8, 2, 0);
    defer s.deinit();
    s.win32_keys = .asked;
    try testing.expect(!s.takesKeyRecords());
    s.feed("\x1b[?9001h");
    try testing.expect(s.takesKeyRecords());
    // Ctrl with a German keyboard's # types 0x1c: VK_OEM_2, scan code 0x2b
    const hash: keys.Win32 = .{ .code = 0xbf, .scan = 0x2b, .char = 0x1c };
    try expectKey(&s, "\x1b[191;43;28;1;8;1_", .{ .key = .backslash, .mods = .{ .ctrl = true }, .win32 = hash });
    try expectKey(&s, "\x1b[191;43;28;0;8;1_", .{ .action = .release, .key = .backslash, .mods = .{ .ctrl = true }, .win32 = hash });
    // AltGr+Q there types an at sign: left Ctrl and right Alt
    try expectKey(&s, "\x1b[81;16;64;1;9;1_", .{ .key = .q, .mods = .{ .ctrl = true, .alt = true, .alt_right = true }, .text = "@", .win32 = .{ .code = 'Q', .scan = 0x10, .char = '@' } });
    // the right Ctrl key alone, an extended one, with Num Lock on
    try expectKey(&s, "\x1b[17;29;0;1;292;1_", .{ .key = .control_right, .mods = .{ .num_lock = true }, .win32 = .{ .code = 0x11, .scan = 0x1d, .extended = true, .char = 0 } });
    // a key's codes do not stay for the next one
    try expectKey(&s, "\x1b[65;30;97;1;0;1_", .{ .key = .a, .text = "a", .unshifted = 'a' });
    s.feed("\x1b[>1u");
    try testing.expect(!s.takesKeyRecords());
    s.win32_keys = .always;
    try testing.expect(s.takesKeyRecords());
}

test "vt mouse: the modes a program sets and clears" {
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

test "vt mouse: reports in the first encoding and in SGR's" {
    var s = try Screen.init(gpa, 400, 10, 0);
    defer s.deinit();
    const press: mouse.Event = .{ .kind = .press, .button = .left, .column = 2, .row = 4 };
    try expectMouse(&s, "", press);
    s.feed("\x1b[?1000h");
    try expectMouse(&s, "\x1b[M\x20\x23\x25", press);
    // a release: button 3 in the first, the button with `m` in SGR's
    var release = press;
    release.kind = .release;
    release.button = .right;
    try expectMouse(&s, "\x1b[M\x23\x23\x25", release);
    // the first encoding cannot say a cell past 223
    var far = press;
    far.column = 300;
    try expectMouse(&s, "", far);
    s.feed("\x1b[?1006h");
    try expectMouse(&s, "\x1b[<0;3;5M", press);
    try expectMouse(&s, "\x1b[<2;3;5m", release);
    try expectMouse(&s, "\x1b[<0;301;5M", far);
    // the wheel, with Shift and Alt
    try expectMouse(&s, "\x1b[<77;10;1M", .{ .kind = .press, .button = .wheel_down, .column = 9, .row = 0, .shift = true, .alt = true });
    // moves: with a button held from 1002, without one only at 1003
    const drag: mouse.Event = .{ .kind = .move, .button = .left, .column = 0, .row = 0, .ctrl = true };
    const hover: mouse.Event = .{ .kind = .move, .button = .none, .column = 0, .row = 0 };
    try expectMouse(&s, "", drag);
    s.feed("\x1b[?1002h");
    try expectMouse(&s, "\x1b[<48;1;1M", drag);
    try expectMouse(&s, "", hover);
    s.feed("\x1b[?1003h");
    try expectMouse(&s, "\x1b[<35;1;1M", hover);
    // presses only, with mode 9
    s.feed("\x1b[?1003l\x1b[?1002l\x1b[?1000l\x1b[?9h");
    try expectMouse(&s, "", release);
}
