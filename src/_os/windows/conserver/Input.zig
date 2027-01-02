//! A console's input: the records waiting to be read, and the modes that say
//! how they are read and what a key becomes. Used with the screen's lock
//! held. Learned from microsoft/terminal's `src/host/inputBuffer.cpp` and
//! `src/host/stream.cpp`.
const std = @import("std");
const rstd = @import("rstd");
const Screen = rstd.vt.Screen;
const codepage = @import("codepage.zig");
const record = @import("record.zig");
const sequences = @import("sequences.zig");

const Input = @This();
const Allocator = std.mem.Allocator;
const Record = record.Record;
const vk = record.vk;

gpa: Allocator,
screen: *Screen,
modes: Modes = .{},
page: u32,
/// The records not read yet, from `head` on.
records: std.ArrayList(Record) = .empty,
head: usize = 0,
/// What a read in bytes had no room for: the rest of a character of
/// several, as records or as text.
rest_records: std.ArrayList(Record) = .empty,
rest_bytes: [8]u8 = undefined,
rest_len: usize = 0,
/// The first record of a character of two bytes, written on its own.
lead: ?Record = null,
/// The control events to send, once the lock is let go.
events: struct { c: bool = false, @"break": bool = false } = .{},
/// Whether Ctrl+S or Pause stopped the output, until the next key.
suspended: bool = false,

/// `SetConsoleMode`'s bits of an input.
pub const Modes = packed struct(u32) {
    processed: bool = true,
    line: bool = true,
    echo: bool = true,
    window: bool = false,
    mouse: bool = true,
    /// Typed over what is there where not set; kept while not `extended`.
    insert: bool = true,
    /// On from the start, as a console window has it: kept while not
    /// `extended`.
    quick_edit: bool = true,
    extended: bool = false,
    auto_position: bool = false,
    vt: bool = false,
    unused: u22 = 0,

    /// Whether mouse events are wanted: quick edit keeps the mouse for the
    /// terminal.
    pub fn wantsMouse(self: Modes) bool {
        return self.mouse and !self.quick_edit;
    }
};

pub fn deinit(self: *Input) void {
    self.records.deinit(self.gpa);
    self.rest_records.deinit(self.gpa);
}

pub fn waiting(self: *const Input) []const Record {
    return self.records.items[self.head..];
}

pub fn flush(self: *Input) void {
    self.records.clearRetainingCapacity();
    self.head = 0;
}

/// A key as it is pressed or let go: Ctrl+C and Ctrl+Break act.
pub fn press(self: *Input, r: Record) Allocator.Error!void {
    const k = r.Event.KeyEvent;
    if (k.bKeyDown != 0) {
        const ctrl = k.dwControlKeyState & record.any_ctrl != 0;
        const alt = k.dwControlKeyState & record.any_alt != 0;
        if (ctrl and !alt and k.wVirtualKeyCode == 'C' and self.modes.processed) {
            self.events.c = true;
            if (!self.suspended) return;
        } else if (ctrl and !alt and k.wVirtualKeyCode == vk.cancel) {
            self.flush();
            self.events.@"break" = true;
            if (!self.suspended) return;
        }
        // Windows' own shortcuts
        else if ((ctrl or alt) and k.wVirtualKeyCode == vk.escape) return;
    }
    _ = try self.write(&.{r});
}

/// Adds records at the end. How many it took.
pub fn write(self: *Input, records: []const Record) Allocator.Error!usize {
    for (records) |r| {
        if (self.stops(r)) continue;
        if (self.modes.vt and r.EventType == record.key_event) {
            var buf: [sequences.max_units]u16 = undefined;
            try self.writeUnits(sequences.ofKey(self.screen, r.Event.KeyEvent, &buf));
            continue;
        }
        if (records.len == 1 and self.head < self.records.items.len and coalesce(&self.records.items[self.records.items.len - 1], r)) return 1;
        try self.append(r);
    }
    return records.len;
}

/// Whether a key stops the output or lets it go on, and is nothing else.
fn stops(self: *Input, r: Record) bool {
    if (r.EventType != record.key_event or r.Event.KeyEvent.bKeyDown == 0) return false;
    const k = r.Event.KeyEvent;
    if (self.suspended) switch (k.wVirtualKeyCode) {
        vk.shift, vk.control, vk.menu, vk.pause, vk.capital, vk.left_win, vk.right_win, vk.num_lock, vk.scroll => {},
        else => {
            self.suspended = false;
            return true;
        },
    };
    const ctrl_s = k.wVirtualKeyCode == 'S' and k.dwControlKeyState & record.any_ctrl != 0 and k.dwControlKeyState & record.any_alt == 0;
    if (!self.modes.line or (k.wVirtualKeyCode != vk.pause and !ctrl_s)) return false;
    self.suspended = true;
    return true;
}

/// Puts records before those waiting.
pub fn prepend(self: *Input, records: []const Record) Allocator.Error!usize {
    const old = try self.gpa.dupe(Record, self.waiting());
    defer self.gpa.free(old);
    self.flush();
    const n = try self.write(records);
    try self.records.appendSlice(self.gpa, old);
    return n;
}

/// Records of `WriteConsoleInputA`, whose characters are bytes.
pub fn writeBytes(self: *Input, records: []const Record, first: bool) Allocator.Error!usize {
    var out: std.ArrayList(Record) = .empty;
    defer out.deinit(self.gpa);
    for (records) |r| {
        if (r.EventType != record.key_event) {
            try out.append(self.gpa, r);
            continue;
        }
        const byte = r.Event.KeyEvent.uChar.AsciiChar;
        if (self.lead == null and codepage.isLead(self.page, byte)) {
            self.lead = r;
            continue;
        }
        const pair = [2]u8{ if (self.lead) |l| l.Event.KeyEvent.uChar.AsciiChar else 0, byte };
        var units: [2]u16 = undefined;
        const n = codepage.toWide(self.page, if (self.lead == null) pair[1..] else &pair, &units);
        var typed = self.lead orelse r;
        self.lead = null;
        for (units[0..n]) |u| {
            typed.Event.KeyEvent.uChar.UnicodeChar = u;
            try out.append(self.gpa, typed);
        }
    }
    return if (first) self.prepend(out.items) else self.write(out.items);
}

/// The terminal gained the keyboard, or lost it.
pub fn focus(self: *Input, gained: bool) Allocator.Error!void {
    if (!self.modes.vt) return self.append(record.focus(gained));
    if (self.screen.modes.focus_events) try self.writeText(if (gained) "\x1b[I" else "\x1b[O");
}

/// Text (UTF-8, whole characters) as it is: what a sequence or the
/// terminal's answers are to a program that reads them.
pub fn writeText(self: *Input, text: []const u8) Allocator.Error!void {
    const buf = try self.gpa.alloc(u16, text.len);
    defer self.gpa.free(buf);
    const units = buf[0..codepage.toWide(codepage.utf8, text, buf)];
    try self.writeUnits(units);
}

/// Text as it is, each unit a key of no place on the keyboard.
pub fn writeUnits(self: *Input, units: []const u16) Allocator.Error!void {
    for (units) |u| {
        if (u == 0) {
            const t = record.Typed.of(0) orelse record.Typed{ .code = 0, .shift = false, .ctrl = false, .alt = false };
            var state: u32 = 0;
            if (t.shift) state |= record.shift;
            if (t.ctrl) state |= record.left_ctrl;
            if (t.alt) state |= record.left_alt;
            try self.append(record.key(true, t.code, 0, 0, state));
        } else try self.append(record.key(true, 0, 0, u, 0));
    }
}

fn append(self: *Input, r: Record) Allocator.Error!void {
    // the records read are let go once they are most of those kept
    if (self.head > 256 and self.head * 2 > self.records.items.len) {
        self.records.replaceRangeAssumeCapacity(0, self.head, &.{});
        self.head = 0;
    }
    try self.records.append(self.gpa, r);
}

/// Joins `r` to the last record, where the two say one thing.
fn coalesce(last: *Record, r: Record) bool {
    if (last.EventType != r.EventType) return false;
    switch (r.EventType) {
        record.mouse_event => {
            if (last.Event.MouseEvent.dwEventFlags != 1 or r.Event.MouseEvent.dwEventFlags != 1) return false;
            last.Event.MouseEvent.dwMousePosition = r.Event.MouseEvent.dwMousePosition;
        },
        record.size_event => last.* = r,
        record.key_event => {
            const a = &last.Event.KeyEvent;
            const b = r.Event.KeyEvent;
            if (a.bKeyDown == 0 or b.bKeyDown == 0 or a.wVirtualScanCode != b.wVirtualScanCode or
                a.uChar.UnicodeChar != b.uChar.UnicodeChar or a.dwControlKeyState != b.dwControlKeyState or
                std.unicode.utf16IsHighSurrogate(b.uChar.UnicodeChar) or std.unicode.utf16IsLowSurrogate(b.uChar.UnicodeChar)) return false;
            a.wRepeatCount +|= b.wRepeatCount;
        },
        else => return false,
    }
    return true;
}

pub const ReadOptions = struct {
    /// Leaves them there.
    peek: bool = false,
    /// Characters as units, not bytes.
    unicode: bool = true,
};

/// Fills `out` with the first records; how many there were.
pub fn read(self: *Input, out: []Record, options: ReadOptions) Allocator.Error!usize {
    self.rest_len = 0;
    if (options.unicode) {
        self.rest_records.clearRetainingCapacity();
        const n = @min(out.len, self.waiting().len);
        @memcpy(out[0..n], self.waiting()[0..n]);
        if (!options.peek) self.drop(n);
        return n;
    }
    var n = @min(out.len, self.rest_records.items.len);
    @memcpy(out[0..n], self.rest_records.items[0..n]);
    if (!options.peek) self.rest_records.replaceRangeAssumeCapacity(0, n, &.{});
    for (self.waiting()) |r| {
        if (n == out.len) break;
        if (!options.peek) self.head += 1;
        if (r.EventType != record.key_event) {
            out[n] = r;
            n += 1;
            continue;
        }
        var bytes: [8]u8 = undefined;
        for (bytes[0..codepage.fromWide(self.page, &.{r.Event.KeyEvent.uChar.UnicodeChar}, &bytes)]) |b| {
            var one = r;
            one.Event.KeyEvent.uChar = .{ .UnicodeChar = b };
            if (n < out.len) {
                out[n] = one;
                n += 1;
            } else if (!options.peek) try self.rest_records.append(self.gpa, one);
        }
    }
    if (self.head == self.records.items.len) self.flush();
    return n;
}

fn drop(self: *Input, n: usize) void {
    self.head += n;
    if (self.head == self.records.items.len) self.flush();
}

/// A key as a read of text takes it.
pub const Char = struct {
    /// The character, or the key where it types none.
    unit: u16,
    state: u32,
    /// Set for a key that edits or moves, whose code `unit` is.
    edits: bool = false,
};

/// The next character typed, passing over what types none; null when there
/// is none. With `editing`, the keys that edit a line come too.
pub fn nextChar(self: *Input, editing: bool) ?Char {
    while (self.waiting().len != 0) {
        const r = &self.records.items[self.head];
        if (r.EventType != record.key_event) {
            self.drop(1);
            continue;
        }
        const k = r.Event.KeyEvent;
        if (k.wRepeatCount > 1) r.Event.KeyEvent.wRepeatCount -= 1 else self.drop(1);
        const unit = k.uChar.UnicodeChar;
        const state = k.dwControlKeyState;
        const edits = editing and isEditingKey(k.wVirtualKeyCode, state);
        if (unit != 0 and !edits) {
            // a character typed by its number with Alt held comes as Alt is let go
            if (k.bKeyDown == 0 and k.wVirtualKeyCode == vk.menu) return .{ .unit = unit, .state = state };
            if (k.bKeyDown != 0 and (self.modes.vt or (k.wVirtualKeyCode != vk.escape and unit != '\n'))) return .{ .unit = unit, .state = state };
        }
        if (k.bKeyDown == 0) continue;
        if (edits) return .{ .unit = k.wVirtualKeyCode, .state = state, .edits = true };
        // the key that types the character 0
        const zero = record.Typed.of(0) orelse continue;
        if (unit == 0 and k.wVirtualKeyCode == zero.code and (state & record.any_alt != 0) == zero.alt and
            (state & record.any_ctrl != 0) == zero.ctrl and (state & record.shift != 0) == zero.shift) return .{ .unit = 0, .state = state };
    }
    return null;
}

fn isEditingKey(code: u16, state: u32) bool {
    const alt = state & record.any_alt != 0;
    const ctrl = state & record.any_ctrl != 0;
    if (!alt and !ctrl) switch (code) {
        vk.escape, vk.prior...vk.down, vk.insert, vk.delete, vk.f1...vk.f1 + 8 => return true,
        else => {},
    };
    if (ctrl) switch (code) {
        vk.end, vk.home, vk.left, vk.right => return true,
        else => {},
    };
    if (alt) switch (code) {
        vk.f1 + 6, vk.f1 + 9 => return true,
        else => {},
    };
    return false;
}

/// Characters into `out`, as units or as bytes of the input's code page;
/// null when there are none.
pub fn readText(self: *Input, out: []u8, unicode: bool) ?usize {
    self.rest_records.clearRetainingCapacity();
    if (unicode) self.rest_len = 0;
    var n: usize = if (unicode) 0 else self.takeRest(out);
    const step: usize = if (unicode) 2 else 1;
    while (out.len - n >= step) {
        const c = self.nextChar(false) orelse break;
        var pair = [2]u16{ c.unit, 0 };
        var len: usize = 1;
        // both halves are one character in bytes
        if (!unicode and std.unicode.utf16IsHighSurrogate(c.unit)) if (self.nextChar(false)) |low| {
            pair[1] = low.unit;
            len = 2;
        };
        n += self.put(out[n..], pair[0..len], unicode);
    }
    return if (n == 0) null else n;
}

/// How many of `units` are one character, as `put` takes them.
pub fn characterLen(units: []const u16, unicode: bool) usize {
    return if (!unicode and units.len > 1 and std.unicode.utf16IsHighSurrogate(units[0]) and std.unicode.utf16IsLowSurrogate(units[1])) 2 else 1;
}

/// The bytes kept of a character that had no room.
pub fn takeRest(self: *Input, out: []u8) usize {
    const n = @min(out.len, self.rest_len);
    @memcpy(out[0..n], self.rest_bytes[0..n]);
    std.mem.copyForwards(u8, &self.rest_bytes, self.rest_bytes[n..self.rest_len]);
    self.rest_len -= n;
    return n;
}

/// One character (`characterLen`) into `out`, which has room for it as a
/// unit or for its first byte; the bytes it has no room for are kept.
pub fn put(self: *Input, out: []u8, character: []const u16, unicode: bool) usize {
    if (unicode) {
        std.mem.writeInt(u16, out[0..2], character[0], .little);
        return 2;
    }
    var bytes: [8]u8 = undefined;
    const len = codepage.fromWide(self.page, character, &bytes);
    const n = @min(len, out.len);
    @memcpy(out[0..n], bytes[0..n]);
    self.rest_len = len - n;
    @memcpy(self.rest_bytes[0..self.rest_len], bytes[n..len]);
    return n;
}
