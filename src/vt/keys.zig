//! The bytes a terminal sends a program for a key, as xterm sends them.
const std = @import("std");
const Modes = @import("Screen.zig").Modes;

pub const Key = enum { up, down, right, left, home, end, insert, delete, page_up, page_down, enter, backspace, tab, escape, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12 };

pub const Mods = struct { shift: bool = false, alt: bool = false, ctrl: bool = false };

/// The bytes of `key` with `mods`, written into `buf` (16 bytes suffice).
pub fn encode(buf: []u8, key: Key, mods: Mods, modes: Modes) []const u8 {
    // xterm's modifier parameter: 1 plus shift 1, alt 2, ctrl 4
    const m: u8 = 1 + @as(u8, @intFromBool(mods.shift)) + 2 * @as(u8, @intFromBool(mods.alt)) + 4 * @as(u8, @intFromBool(mods.ctrl));
    const plain = m == 1;
    return switch (key) {
        .up, .down, .right, .left, .home, .end => {
            const final: u8 = switch (key) {
                .up => 'A',
                .down => 'B',
                .right => 'C',
                .left => 'D',
                .home => 'H',
                else => 'F',
            };
            if (!plain) return fmt(buf, "\x1b[1;{d}{c}", .{ m, final });
            const intro: u8 = if (modes.application_cursor) 'O' else '[';
            return fmt(buf, "\x1b{c}{c}", .{ intro, final });
        },
        .insert, .delete, .page_up, .page_down, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => {
            const code: u8 = switch (key) {
                .insert => 2,
                .delete => 3,
                .page_up => 5,
                .page_down => 6,
                .f5 => 15,
                .f6 => 17,
                .f7 => 18,
                .f8 => 19,
                .f9 => 20,
                .f10 => 21,
                .f11 => 23,
                else => 24,
            };
            if (!plain) return fmt(buf, "\x1b[{d};{d}~", .{ code, m });
            return fmt(buf, "\x1b[{d}~", .{code});
        },
        .f1, .f2, .f3, .f4 => {
            const final: u8 = switch (key) {
                .f1 => 'P',
                .f2 => 'Q',
                .f3 => 'R',
                else => 'S',
            };
            if (!plain) return fmt(buf, "\x1b[1;{d}{c}", .{ m, final });
            return fmt(buf, "\x1bO{c}", .{final});
        },
        .enter => withAlt(buf, mods, '\r'),
        .backspace => withAlt(buf, mods, if (mods.ctrl) 0x08 else 0x7f),
        .tab => if (mods.shift) fmt(buf, "\x1b[Z", .{}) else withAlt(buf, mods, '\t'),
        .escape => withAlt(buf, mods, 0x1b),
    };
}

/// The bytes of a typed character: Ctrl makes a control character of a
/// letter, Alt puts ESC before it.
pub fn encodeChar(buf: []u8, char: u21, mods: Mods) []const u8 {
    var c = char;
    if (mods.ctrl) {
        c = switch (c) {
            'a'...'z' => c - 'a' + 1,
            'A'...'Z' => c - 'A' + 1,
            '@', ' ', '2' => 0,
            '[', '3' => 0x1b,
            '\\', '4' => 0x1c,
            ']', '5' => 0x1d,
            '^', '6' => 0x1e,
            '_', '-', '7' => 0x1f,
            '?', '8' => 0x7f,
            else => c,
        };
    }
    var n: usize = 0;
    if (mods.alt) {
        buf[0] = 0x1b;
        n = 1;
    }
    n += std.unicode.utf8Encode(c, buf[n..]) catch return buf[0..0];
    return buf[0..n];
}

fn withAlt(buf: []u8, mods: Mods, byte: u8) []const u8 {
    if (mods.alt) return fmt(buf, "\x1b{c}", .{byte});
    buf[0] = byte;
    return buf[0..1];
}

fn fmt(buf: []u8, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, f, args) catch buf[0..0];
}
