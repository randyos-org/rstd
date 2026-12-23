//! Windows' input records (`INPUT_RECORD`), and the ones a typed character
//! stands for.
const std = @import("std");
const win32 = @import("win32");

const console = win32.system.console;
const user32 = win32.user32;

pub const Record = console.INPUT_RECORD;

/// `EventType`.
pub const key_event = 1;
pub const mouse_event = 2;
pub const size_event = 4;
pub const focus_event = 0x10;

/// `dwControlKeyState`.
pub const right_alt: u32 = 0x1;
pub const left_alt: u32 = 0x2;
pub const right_ctrl: u32 = 0x4;
pub const left_ctrl: u32 = 0x8;
pub const shift: u32 = 0x10;
pub const num_lock: u32 = 0x20;
pub const enhanced: u32 = 0x100;
pub const any_alt = right_alt | left_alt;
pub const any_ctrl = right_ctrl | left_ctrl;

/// `VK_`; letters and digits are their characters.
pub const vk = struct {
    pub const cancel = 0x03;
    pub const back = 0x08;
    pub const tab = 0x09;
    pub const @"return" = 0x0D;
    pub const shift = 0x10;
    pub const control = 0x11;
    pub const menu = 0x12;
    pub const pause = 0x13;
    pub const capital = 0x14;
    pub const escape = 0x1B;
    pub const space = 0x20;
    pub const prior = 0x21;
    pub const next = 0x22;
    pub const end = 0x23;
    pub const home = 0x24;
    pub const left = 0x25;
    pub const up = 0x26;
    pub const right = 0x27;
    pub const down = 0x28;
    pub const insert = 0x2D;
    pub const delete = 0x2E;
    pub const left_win = 0x5B;
    pub const right_win = 0x5C;
    pub const f1 = 0x70;
    pub const f24 = 0x87;
    pub const num_lock = 0x90;
    pub const scroll = 0x91;
    pub const packet = 0xE7;
};

pub fn key(down: bool, code: u16, scan: u16, unit: u16, state: u32) Record {
    var r = std.mem.zeroes(Record);
    r.EventType = key_event;
    r.Event = .{ .KeyEvent = .{
        .bKeyDown = @intFromBool(down),
        .wRepeatCount = 1,
        .wVirtualKeyCode = code,
        .wVirtualScanCode = scan,
        .uChar = .{ .UnicodeChar = unit },
        .dwControlKeyState = state,
    } };
    return r;
}

pub fn focus(gained: bool) Record {
    var r = std.mem.zeroes(Record);
    r.EventType = focus_event;
    r.Event = .{ .FocusEvent = .{ .bSetFocus = @intFromBool(gained) } };
    return r;
}

pub fn size(columns: i16, rows: i16) Record {
    var r = std.mem.zeroes(Record);
    r.EventType = size_event;
    r.Event = .{ .WindowBufferSizeEvent = .{ .dwSize = .{ .X = columns, .Y = rows } } };
    return r;
}

pub fn mouse(column: i16, row: i16, buttons: u32, state: u32, flags: u32) Record {
    var r = std.mem.zeroes(Record);
    r.EventType = mouse_event;
    r.Event = .{ .MouseEvent = .{ .dwMousePosition = .{ .X = column, .Y = row }, .dwButtonState = buttons, .dwControlKeyState = state, .dwEventFlags = flags } };
    return r;
}

/// The key's place on the keyboard.
pub fn scanCode(code: u16) u16 {
    return @truncate(user32.MapVirtualKeyW(code, .K_TO_VSC));
}

/// The key that types a character, and what is held with it.
pub const Typed = struct {
    code: u16,
    shift: bool,
    ctrl: bool,
    alt: bool,

    /// Null where no key of the keyboard's layout types it.
    pub fn of(unit: u16) ?Typed {
        const v: u16 = @bitCast(user32.VkKeyScanW(unit));
        if (v == 0xFFFF) return null;
        return .{ .code = v & 0xFF, .shift = v & 0x100 != 0, .ctrl = v & 0x200 != 0, .alt = v & 0x400 != 0 };
    }
};

/// Records for one key.
pub const Keys = struct {
    buf: [8]Record = undefined,
    len: usize = 0,

    fn add(self: *Keys, r: Record) void {
        self.buf[self.len] = r;
        self.len += 1;
    }

    pub fn slice(self: *const Keys) []const Record {
        return self.buf[0..self.len];
    }

    /// The key pressed and let go with what `state` says held, each of
    /// those pressed before and let go after.
    pub fn press(code: u16, unit: u16, state: u32) Keys {
        var out: Keys = .{};
        const held = [_]struct { u32, u16 }{ .{ shift, vk.shift }, .{ left_alt, vk.menu }, .{ left_ctrl, vk.control } };
        var now: u32 = 0;
        for (held) |h| {
            if (state & h[0] == 0) continue;
            now |= h[0];
            out.add(key(true, h[1], scanCode(h[1]), 0, now));
        }
        const scan = scanCode(code);
        out.add(key(true, code, scan, unit, state));
        out.add(key(false, code, scan, unit, state));
        var i: usize = held.len;
        while (i > 0) {
            i -= 1;
            const h = held[i];
            if (state & h[0] == 0) continue;
            now &= ~h[0];
            out.add(key(false, h[1], scanCode(h[1]), 0, now));
        }
        return out;
    }

    /// A character of text, as if typed: by a key of the layout where there
    /// is one, with no key otherwise.
    pub fn text(unit: u16) Keys {
        const t = Typed.of(unit) orelse Typed{ .code = 0, .shift = false, .ctrl = false, .alt = false };
        const alt_gr = t.ctrl and t.alt;
        var out: Keys = .{};
        if (alt_gr) {
            out.add(key(true, vk.menu, menu_scan, 0, enhanced | left_ctrl | right_alt));
        } else if (t.shift) {
            out.add(key(true, vk.shift, shift_scan, 0, shift));
        }
        var state: u32 = 0;
        if (t.shift) state |= shift;
        if (t.ctrl) state |= left_ctrl;
        if (t.alt) state |= right_alt;
        const scan = scanCode(t.code);
        out.add(key(true, t.code, scan, unit, state));
        out.add(key(false, t.code, scan, unit, state));
        if (alt_gr) {
            out.add(key(false, vk.menu, menu_scan, 0, enhanced));
        } else if (t.shift) {
            out.add(key(false, vk.shift, shift_scan, 0, 0));
        }
        return out;
    }
};

const menu_scan = 0x38;
const shift_scan = 0x2A;
