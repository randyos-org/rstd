//! What a terminal sends for keys, the mouse and pasted text, back into
//! input records: xterm's sequences, and Windows' key records in a sequence
//! (win32-input-mode). A program that reads sequences
//! (`ENABLE_VIRTUAL_TERMINAL_INPUT`) gets them as they are. Learned from
//! microsoft/terminal's `src/terminal/parser/InputStateMachineEngine.cpp`.
const std = @import("std");
const win32 = @import("win32");
const codepage = @import("codepage.zig");
const Input = @import("Input.zig");
const record = @import("record.zig");

const Decoder = @This();
const Error = std.mem.Allocator.Error;
const Keys = record.Keys;
const vk = record.vk;

state: enum { ground, escape, csi, ss3, string, string_escape } = .ground,
/// The sequence so far, from its escape on.
sequence: std.ArrayList(u8) = .empty,
/// The mouse's buttons that are down, as records have them.
buttons: u32 = 0,
click: ?Click = null,

/// The last press, which another soon after makes a double click.
const Click = struct { column: i16, row: i16, button: u32, time: u64 };

/// A sequence longer than this is given up.
const max_sequence = 1 << 20;

pub fn deinit(self: *Decoder, gpa: std.mem.Allocator) void {
    self.sequence.deinit(gpa);
}

/// Reads `bytes` (UTF-8, whole characters) as one thing the terminal sends:
/// an escape at their end is the key.
pub fn feed(self: *Decoder, in: *Input, bytes: []const u8) Error!void {
    var from: usize = 0;
    var i: usize = 0;
    while (i < bytes.len) : (i += 1) {
        const b = bytes[i];
        if (self.state == .ground) {
            if (b >= 0x20 and b != 0x7F) continue;
            try text(in, bytes[from..i]);
            from = i + 1;
            if (b != 0x1B) try control(in, b, false) else try self.begin(in, b);
            continue;
        }
        try self.next(in, b);
        from = i + 1;
    }
    if (self.state == .ground) return text(in, bytes[from..]);
    if (self.state == .escape) {
        self.state = .ground;
        try control(in, 0x1B, false);
    } else if (self.sequence.items.len == 2) {
        self.state = .ground;
        try escape(in, self.sequence.items[1]);
    }
}

fn begin(self: *Decoder, in: *Input, byte: u8) Error!void {
    self.sequence.clearRetainingCapacity();
    try self.sequence.append(in.gpa, byte);
    self.state = .escape;
}

fn next(self: *Decoder, in: *Input, byte: u8) Error!void {
    try self.sequence.append(in.gpa, byte);
    switch (self.state) {
        .ground => unreachable,
        .escape => switch (byte) {
            '[' => self.state = .csi,
            'O' => self.state = .ss3,
            ']', 'P', '_', '^', 'X' => self.state = .string,
            0x1B => {
                try control(in, 0x1B, false);
                try self.begin(in, byte);
            },
            else => {
                self.state = .ground;
                try escape(in, byte);
            },
        },
        .csi => if (byte >= 0x40 and byte <= 0x7E) {
            self.state = .ground;
            if (!try self.dispatch(in, byte)) try in.writeText(self.sequence.items);
        } else if (byte < 0x20) {
            self.state = .ground;
            try control(in, byte, false);
        },
        .ss3 => {
            self.state = .ground;
            if (in.modes.vt) return in.writeText(self.sequence.items);
            if (cursorKey(byte)) |code| try press(in, code, 0);
        },
        .string => switch (byte) {
            0x07 => {
                self.state = .ground;
                try in.writeText(self.sequence.items);
            },
            0x1B => self.state = .string_escape,
            else => if (self.sequence.items.len > max_sequence) {
                self.state = .ground;
            },
        },
        .string_escape => if (byte == '\\') {
            self.state = .ground;
            try in.writeText(self.sequence.items);
        } else {
            // given up for the sequence that starts
            if (in.modes.vt) try in.writeText(self.sequence.items[0 .. self.sequence.items.len - 2]);
            try self.begin(in, 0x1B);
            try self.next(in, byte);
        },
    }
}

/// Characters, each as if typed, or as they are to a program that reads
/// sequences.
fn text(in: *Input, bytes: []const u8) Error!void {
    if (bytes.len == 0) return;
    if (in.modes.vt) return in.writeText(bytes);
    const buf = try in.gpa.alloc(u16, bytes.len);
    defer in.gpa.free(buf);
    const units = buf[0..codepage.toWide(codepage.utf8, bytes, buf)];
    for (units) |u| _ = try in.write(Keys.text(u).slice());
}

/// An escape and a character: the key with Alt.
fn escape(in: *Input, byte: u8) Error!void {
    if (in.modes.vt) return in.writeText(&.{ 0x1B, byte });
    if (byte < 0x20 or byte == 0x7F) return control(in, byte, true);
    const t = record.Typed.of(byte) orelse return;
    _ = try in.write(Keys.press(t.code, byte, stateOf(t) | record.left_alt).slice());
}

fn stateOf(t: record.Typed) u32 {
    var state: u32 = 0;
    if (t.shift) state |= record.shift;
    if (t.ctrl) state |= record.left_ctrl;
    if (t.alt) state |= record.left_alt;
    return state;
}

/// The key that sends a control character.
fn control(in: *Input, byte: u8, alt: bool) Error!void {
    var state: u32 = if (alt) record.left_alt else 0;
    if (byte == 3 and !alt) {
        try in.press(record.key(true, 'C', 0, 3, record.left_ctrl));
        return in.press(record.key(false, 'C', 0, 3, record.left_ctrl));
    }
    const code: u16, const unit: u16 = switch (byte) {
        0x08 => .{ vk.back, 0x7F },
        0x7F => .{ vk.back, 0x08 },
        '\r' => .{ vk.@"return", '\r' },
        '\t' => .{ vk.tab, '\t' },
        0x1B => .{ vk.escape, 0x1B },
        else => blk: {
            const t = record.Typed.of(byte) orelse return;
            state |= stateOf(t);
            break :blk .{ t.code, byte };
        },
    };
    switch (byte) {
        '\r', '\t', 0x1B, 0x7F => {},
        else => state |= record.left_ctrl,
    }
    _ = try in.write(Keys.press(code, unit, state).slice());
}

/// A key that types nothing.
fn press(in: *Input, code: u16, state: u32) Error!void {
    const unit: u16 = @truncate(win32.user32.MapVirtualKeyW(code, .K_TO_CHAR));
    _ = try in.write(Keys.press(code, unit, state).slice());
}

fn cursorKey(final: u8) ?u16 {
    return switch (final) {
        'A' => vk.up,
        'B' => vk.down,
        'C' => vk.right,
        'D' => vk.left,
        'H' => vk.home,
        'F' => vk.end,
        'P'...'S' => vk.f1 + (final - 'P'),
        else => null,
    };
}

const max_parameters = 8;

/// The sequence's numbers; one not given is null.
fn parameters(bytes: []const u8) [max_parameters]?u32 {
    var out: [max_parameters]?u32 = @splat(null);
    var it = std.mem.splitScalar(u8, bytes, ';');
    for (&out) |*o| o.* = std.fmt.parseInt(u32, it.next() orelse break, 10) catch null;
    return out;
}

/// Acts on a whole sequence that starts `ESC [`; false for one that means
/// nothing here, which the program gets as it is.
fn dispatch(self: *Decoder, in: *Input, final: u8) Error!bool {
    const body = self.sequence.items[2 .. self.sequence.items.len - 1];
    if (body.len != 0 and body[0] == '<' and (final == 'M' or final == 'm')) {
        if (in.modes.vt) return false;
        try self.mouse(in, parameters(body[1..]), final == 'M');
        return true;
    }
    for (body) |b| if (!std.ascii.isDigit(b) and b != ';') return false;
    const p = parameters(body);
    switch (final) {
        'I', 'O' => {
            try in.focus(final == 'I');
            return true;
        },
        '_' => {
            var r = record.key(p[3] orelse 0 != 0, short(p[0] orelse 0), short(p[1] orelse 0), short(p[2] orelse 0), p[4] orelse 0);
            r.Event.KeyEvent.wRepeatCount = short(p[5] orelse 1);
            try in.press(r);
            return true;
        },
        else => {},
    }
    if (in.modes.vt) return false;
    const state = modifiers(p[1]);
    switch (final) {
        '~' => {
            const code: u16 = switch (p[0] orelse 0) {
                1 => vk.home,
                2 => vk.insert,
                3 => vk.delete,
                4 => vk.end,
                5 => vk.prior,
                6 => vk.next,
                15 => vk.f1 + 4,
                17...21 => |n| @intCast(vk.f1 + 5 + n - 17),
                23, 24 => |n| @intCast(vk.f1 + 10 + n - 23),
                else => return true,
            };
            try press(in, code, state | if (code < vk.f1) record.enhanced else 0);
        },
        'Z' => try press(in, vk.tab, record.shift),
        else => {
            const code = cursorKey(final) orelse return false;
            try press(in, code, state | if (code < vk.f1) record.enhanced else 0);
        },
    }
    return true;
}

fn short(v: u32) u16 {
    return @intCast(@min(v, std.math.maxInt(u16)));
}

fn modifiers(parameter: ?u32) u32 {
    const bits = (parameter orelse 1) -| 1;
    var state: u32 = 0;
    if (bits & 1 != 0) state |= record.shift;
    if (bits & 2 != 0) state |= record.left_alt;
    if (bits & 4 != 0) state |= record.left_ctrl;
    return state;
}

const moved = 1;
const double_click = 2;
const wheeled = 4;
const wheeled_across = 8;
/// One notch of the wheel as a terminal's report has it, in the high word.
const notch_up: u32 = 0x00800000;
const notch_down: u32 = 0xFF800000;

/// xterm's report of the mouse (SGR, 1006).
fn mouse(self: *Decoder, in: *Input, p: [max_parameters]?u32, down: bool) Error!void {
    const n = p[0] orelse 0;
    const column = place(p[1]);
    const row = place(p[2]);
    var flags: u32 = 0;
    var buttons = self.buttons;
    const button: u32 = switch ((n & 3) | (n & 0xC0) >> 4) {
        0 => 1,
        1 => 4,
        2 => 2,
        3 => 0,
        4, 7 => |b| blk: {
            buttons |= notch_up;
            flags = if (b == 4) wheeled else wheeled_across;
            break :blk 0;
        },
        5, 6 => |b| blk: {
            buttons |= notch_down;
            flags = if (b == 5) wheeled else wheeled_across;
            break :blk 0;
        },
        else => return,
    };
    if (down) {
        buttons |= button;
        const now = win32.kernel32.GetTickCount64();
        if (button != 0) {
            if (self.click) |c| if (c.column == column and c.row == row and c.button == button and now - c.time < win32.user32.GetDoubleClickTime()) {
                flags |= double_click;
            };
            self.click = if (flags & double_click != 0) null else .{ .column = column, .row = row, .button = button, .time = now };
        }
    } else buttons &= ~button;
    if (n & 32 != 0) flags |= moved;
    self.buttons = buttons & 0xFFFF;
    var state: u32 = 0;
    if (n & 4 != 0) state |= record.shift;
    if (n & 8 != 0) state |= record.left_alt;
    if (n & 16 != 0) state |= record.left_ctrl;
    _ = try in.write(&.{record.mouse(column, row, buttons, state, flags)});
}

fn place(parameter: ?u32) i16 {
    return @intCast(@min((parameter orelse 1) -| 1, std.math.maxInt(i16)));
}

test {
    if (@import("../../../vt/ghostty.zig").available) _ = @import("_test/input.zig");
}
