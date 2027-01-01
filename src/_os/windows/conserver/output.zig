//! What programs write, as the output modes say: with
//! `ENABLE_VIRTUAL_TERMINAL_PROCESSING` the screen reads it, sequences and
//! all; without, control characters are acted on by the few rules of
//! Windows' consoles, or shown as glyphs, and nothing is a sequence.
//! Learned from microsoft/terminal's `src/host/_stream.cpp`.
const std = @import("std");
const Screen = @import("../../../vt/Screen.zig");
const host = @import("../../../vt/host.zig");
const codepage = @import("codepage.zig");

pub const Modes = struct {
    /// `ENABLE_PROCESSED_OUTPUT`: control characters are acted on.
    processed: bool = true,
    /// `ENABLE_VIRTUAL_TERMINAL_PROCESSING`; nothing without `processed`.
    vt: bool = false,
};

/// Writes `text` (UTF-8). `page` is the output's code page, which has the
/// glyphs of control characters.
pub fn write(screen: *Screen, modes: Modes, page: u32, text: []const u8) void {
    if (modes.processed and modes.vt) {
        // DEL is nothing to Windows' consoles, and a character to libghostty-vt
        var pieces = std.mem.splitScalar(u8, text, 0x7F);
        while (pieces.next()) |piece| host.put(screen, piece);
        return screen.refresh();
    }
    var l: Legacy = .{ .screen = screen, .wraps = host.isSet(screen, host.autowrap) };
    if (host.cursor(screen).pending_wrap and l.wraps) host.put(screen, "\r\n");
    defer screen.refresh();
    var from: usize = 0;
    for (text, 0..) |byte, i| {
        if (byte >= 0x20 and byte != 0x7F) {
            // the second control characters (U+0080 to U+009F) have no glyph
            if (byte != 0xC2 or i + 1 >= text.len or text[i + 1] >= 0xA0) continue;
            l.print(text[from..i]);
            l.print("?");
            from = i + 2;
            continue;
        }
        l.print(text[from..i]);
        from = i + 1;
        if (modes.processed) l.control(page, byte) else l.printChar(codepage.glyph(byte));
    }
    l.print(text[@min(from, text.len)..]);
}

const Legacy = struct {
    screen: *Screen,
    wraps: bool,

    /// Text without control characters. A row it fills is left at once,
    /// not with the next character.
    fn print(self: Legacy, text: []const u8) void {
        if (text.len == 0) return;
        host.put(self.screen, text);
        if (self.wraps and host.cursor(self.screen).pending_wrap) host.put(self.screen, "\r\n");
    }

    fn printChar(self: Legacy, char: u21) void {
        var buf: [4]u8 = undefined;
        self.print(buf[0 .. std.unicode.utf8Encode(char, &buf) catch return]);
    }

    fn control(self: Legacy, page: u32, byte: u8) void {
        switch (byte) {
            0 => self.print(" "),
            // the line feed goes to the first column as the mode for it says
            0x07, '\n', '\r' => host.put(self.screen, &.{byte}),
            0x08 => self.back(),
            '\t' => {
                const x = host.cursor(self.screen).column;
                const n = @min(self.screen.columns - x, 8 - (x & 7));
                self.print("        "[0..n]);
            },
            else => if (codepage.glyphIn(page, byte)) |g| self.printChar(g),
        }
    }

    /// One character back in the row, both cells of a wide one.
    fn back(self: Legacy) void {
        const at = host.cursor(self.screen);
        if (at.column == 0) return;
        const wide = at.column > 1 and host.isTail(self.screen, at.column - 1, at.row);
        host.put(self.screen, if (wide) "\x08\x08" else "\x08");
    }
};

test {
    if (@import("../../../vt/ghostty.zig").available) _ = @import("_test/output.zig");
}
