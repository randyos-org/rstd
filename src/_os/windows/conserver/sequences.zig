//! What a key is to a program that reads sequences
//! (`ENABLE_VIRTUAL_TERMINAL_INPUT`): characters as they are, the other
//! keys as libghostty-vt's encoder makes them from the terminal's modes
//! (`rstd.vt.keys`), or Windows' key records in a sequence where the
//! program asked for those (win32-input-mode). Learned from
//! microsoft/terminal's `src/terminal/input/terminalInput.cpp`.
const std = @import("std");
const win32 = @import("win32");
const Screen = @import("../../../vt/Screen.zig");
const keys = @import("../../../vt/keys.zig");
const record = @import("record.zig");

const KeyEvent = win32.system.console.KEY_EVENT_RECORD;
const vk = record.vk;

/// Room for any key's sequence.
pub const max_units = 128;

/// The units `k` is, in `out`; none for one that sends nothing.
pub fn ofKey(screen: *Screen, k: KeyEvent, out: *[max_units]u16) []const u16 {
    var bytes: [max_units]u8 = undefined;
    const kitty = screen.modes.kitty_keys != 0;
    if (screen.modes.win32_input and !kitty) return wide(std.fmt.bufPrint(&bytes, "\x1b[{d};{d};{d};{d};{d};{d}_", .{
        k.wVirtualKeyCode, k.wVirtualScanCode, k.uChar.UnicodeChar, @intFromBool(k.bKeyDown != 0), @as(u16, @truncate(k.dwControlKeyState)), k.wRepeatCount,
    }) catch unreachable, out);
    const down = k.bKeyDown != 0;
    const code = k.wVirtualKeyCode;
    const unit = k.uChar.UnicodeChar;
    // text no key came with
    if (down and (code == 0 or code == vk.packet)) return one(unit, out);
    if (!down and !kitty) {
        // a character typed by its number with Alt held
        return if (code == vk.menu and unit != 0) one(unit, out) else out[0..0];
    }
    switch (code) {
        vk.shift, vk.control, vk.menu => return out[0..0],
        else => {},
    }
    const state = k.dwControlKeyState;
    const any_alt = state & record.any_alt != 0;
    const any_ctrl = state & record.any_ctrl != 0;
    // Ctrl and Alt with a character are AltGr, which typed it
    const alt_gr = any_alt and any_ctrl and unit > 0x20 and unit != 0x7F;
    const mods: keys.Mods = .{ .shift = state & record.shift != 0, .alt = any_alt and !alt_gr, .ctrl = any_ctrl and !alt_gr };
    const key = keyOf(code);
    if (!kitty and !screen.modes.modify_other_keys) switch (key) {
        .backspace => return prefixed(mods.alt, if (mods.ctrl) 0x08 else 0x7F, out),
        .enter => return prefixed(mods.alt, if (mods.ctrl) '\n' else '\r', out),
        .tab => if (!mods.shift) return prefixed(mods.alt, '\t', out),
        .pause => return one(0x1A, out),
        .unidentified, .space, .escape => return typed(code, unit, mods, out),
        else => {},
    };
    var text: [4]u8 = undefined;
    const plain: u21 = @truncate(win32.user32.MapVirtualKeyW(code, .K_TO_CHAR) & 0xFFFF);
    const char: u21 = if (unit >= 0x20 and unit != 0x7F) unit else plain;
    const n = if (char >= 0x20 and char != 0x7F) std.unicode.utf8Encode(char, &text) catch 0 else 0;
    return wide(screen.effects.keys.encode(screen.terminal, false, &bytes, .{
        .action = if (down) .press else .release,
        .key = key,
        .mods = mods,
        .text = text[0..n],
        .unshifted = std.ascii.toLower(if (plain < 0x80) @intCast(plain) else 0),
    }), out);
}

/// A character's key, as terminals have always sent them: with Ctrl its
/// control character, after an escape with Alt.
fn typed(code: u16, unit: u16, mods: keys.Mods, out: *[max_units]u16) []const u16 {
    var u = unit;
    if (u != 0 and !(mods.ctrl and code == vk.space)) {
        if (mods.ctrl) u = controlOf(u);
    } else if (mods.alt or mods.ctrl) {
        // keys that type nothing with these held: what they type alone
        const alone: u16 = @truncate(win32.user32.MapVirtualKeyW(code, .K_TO_CHAR));
        if (alone == 0) return out[0..0];
        u = std.ascii.toLower(@truncate(alone));
        if (mods.ctrl) {
            u = controlOf(u);
            if (u >= ' ' and code >= '2' and code <= 'Z') u = controlOf(code);
        }
    } else return out[0..0];
    return prefixed(mods.alt, u, out);
}

fn controlOf(unit: u16) u16 {
    return switch (unit) {
        '@'...'~' => unit & 0x1F,
        ' ', '2' => 0,
        '3'...'7' => unit - '3' + 0x1B,
        '/' => 0x1F,
        '?', '8' => 0x7F,
        else => unit,
    };
}

fn one(unit: u16, out: *[max_units]u16) []const u16 {
    out[0] = unit;
    return out[0..1];
}

fn prefixed(escape: bool, unit: u16, out: *[max_units]u16) []const u16 {
    if (!escape) return one(unit, out);
    out[0..2].* = .{ 0x1B, unit };
    return out[0..2];
}

fn wide(bytes: []const u8, out: *[max_units]u16) []const u16 {
    return out[0 .. std.unicode.utf8ToUtf16Le(out, bytes) catch 0];
}

fn keyOf(code: u16) keys.Key {
    return switch (code) {
        vk.back => .backspace,
        vk.tab => .tab,
        vk.@"return" => .enter,
        vk.pause => .pause,
        vk.escape => .escape,
        vk.space => .space,
        vk.prior => .page_up,
        vk.next => .page_down,
        vk.end => .end,
        vk.home => .home,
        vk.left => .arrow_left,
        vk.up => .arrow_up,
        vk.right => .arrow_right,
        vk.down => .arrow_down,
        vk.insert => .insert,
        vk.delete => .delete,
        vk.f1...vk.f24 => after(.f1, code - vk.f1),
        else => .unidentified,
    };
}

fn after(first: keys.Key, n: u16) keys.Key {
    return @fromBackingInt(@intCast(@backingInt(first) + n));
}
