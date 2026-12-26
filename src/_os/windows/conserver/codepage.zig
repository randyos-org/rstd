//! Text in a code page, as programs write it in pieces that may part a
//! character, and the glyphs of the control characters.
const std = @import("std");
const win32 = @import("win32");
const Utf16 = @import("Utf16.zig");

const kernel32 = win32.kernel32;

pub const utf8 = 65001;

pub fn isValid(page: u32) bool {
    return kernel32.IsValidCodePage(page) != 0;
}

/// The one Windows' consoles start with.
pub fn default() u32 {
    return kernel32.GetOEMCP();
}

/// Text on its way to the screen, whose last character may be half there.
pub const Decoder = struct {
    page: u32 = 0,
    /// The first bytes of a character still to be written.
    part: [4]u8 = undefined,
    part_len: u8 = 0,

    /// The most bytes of `next` at once.
    pub const max_in = 2048;
    /// Room for what they make.
    pub const max_out = 3 * (max_in + 4) + 3;

    /// `bytes` of code page `page` as UTF-8, in `out` or as they are; what a
    /// character is missing is kept for the next piece.
    pub fn next(self: *Decoder, page: u32, bytes: []const u8, out: *[max_out]u8) []const u8 {
        std.debug.assert(bytes.len <= max_in);
        if (page != self.page) self.* = .{ .page = page };
        if (page == utf8 and self.part_len == 0) {
            const whole = bytes.len - unfinished(bytes);
            self.keep(bytes[whole..]);
            return bytes[0..whole];
        }
        var joined: [max_in + 4]u8 = undefined;
        @memcpy(joined[0..self.part_len], self.part[0..self.part_len]);
        @memcpy(joined[self.part_len..][0..bytes.len], bytes);
        const all = joined[0 .. self.part_len + bytes.len];
        const whole = all.len - if (page == utf8) unfinished(all) else leadAtEnd(page, all);
        self.keep(all[whole..]);
        if (page == utf8) {
            @memcpy(out[0..whole], all[0..whole]);
            return out[0..whole];
        }
        var wide: [max_in + 4]u16 = undefined;
        const n = toWide(page, all[0..whole], &wide);
        var utf16: Utf16 = .{};
        return utf16.next(wide[0..n], out);
    }

    fn keep(self: *Decoder, bytes: []const u8) void {
        self.part_len = @intCast(bytes.len);
        @memcpy(self.part[0..bytes.len], bytes);
    }
};

/// The bytes at the end that start a character of UTF-8 without ending it.
fn unfinished(bytes: []const u8) usize {
    var n: usize = 1;
    while (n <= @min(3, bytes.len)) : (n += 1) {
        const b = bytes[bytes.len - n];
        if (b & 0xC0 == 0x80) continue;
        const need = std.unicode.utf8ByteSequenceLength(b) catch return 0;
        return if (need > n) n else 0;
    }
    return 0;
}

/// 1 where the last byte is the first of a character of two.
fn leadAtEnd(page: u32, bytes: []const u8) usize {
    var i: usize = 0;
    while (i < bytes.len) : (i += 1) {
        if (!isLead(page, bytes[i])) continue;
        i += 1;
        if (i == bytes.len) return 1;
    }
    return 0;
}

/// Whether `byte` is the first of a character of two in `page`.
pub fn isLead(page: u32, byte: u8) bool {
    return kernel32.IsDBCSLeadByteEx(page, byte) != 0;
}

/// How many units of `out` hold `bytes`; 0 if it is too small.
pub fn toWide(page: u32, bytes: []const u8, out: []u16) usize {
    if (bytes.len == 0) return 0;
    return @intCast(@max(0, kernel32.MultiByteToWideChar(page, .{}, @ptrCast(bytes.ptr), @intCast(bytes.len), @ptrCast(out.ptr), @intCast(out.len))));
}

/// How many bytes of `out` hold `units`; with no `out`, how many it takes.
pub fn fromWide(page: u32, units: []const u16, out: []u8) usize {
    if (units.len == 0) return 0;
    return @intCast(@max(0, kernel32.WideCharToMultiByte(page, 0, @ptrCast(units.ptr), @intCast(units.len), if (out.len == 0) null else @ptrCast(out.ptr), @intCast(out.len), null, null)));
}

/// What a control character is shown as, in `page`; null for nothing.
pub fn glyphIn(page: u32, control: u8) ?u21 {
    var unit: u16 = 0;
    if (kernel32.MultiByteToWideChar(page, .{ .USEGLYPHCHARS = 1 }, @ptrCast(&control), 1, @ptrCast(&unit), 1) != 1 or unit == 0) return null;
    // UTF-8 has none of its own
    return if (unit < 0x20 or unit == 0x7F) glyph(control) else unit;
}

/// What a control character is shown as where it is not acted on: the
/// glyphs of code page 437.
pub fn glyph(control: u8) u21 {
    return if (control == 0x7F) '\u{2302}' else glyphs[control];
}

const glyphs = [32]u21{
    ' ',        '\u{263A}', '\u{263B}', '\u{2665}', '\u{2666}', '\u{2663}', '\u{2660}', '\u{2022}',
    '\u{25D8}', '\u{25CB}', '\u{25D9}', '\u{2642}', '\u{2640}', '\u{266A}', '\u{266B}', '\u{263C}',
    '\u{25BA}', '\u{25C4}', '\u{2195}', '\u{203C}', '\u{00B6}', '\u{00A7}', '\u{25AC}', '\u{21A8}',
    '\u{2191}', '\u{2193}', '\u{2192}', '\u{2190}', '\u{221F}', '\u{2194}', '\u{25B2}', '\u{25BC}',
};

test "conserver code pages: characters parted between writes" {
    var d: Decoder = .{};
    var out: [Decoder.max_out]u8 = undefined;
    const expectEqualStrings = std.testing.expectEqualStrings;
    try expectEqualStrings("a", d.next(utf8, "a\xF0\x9F", &out));
    try expectEqualStrings("", d.next(utf8, "\x98", &out));
    try expectEqualStrings("\u{1F600}b", d.next(utf8, "\x80b", &out));
    try expectEqualStrings("\u{E9}\u{263A}"[0..2], d.next(437, "\x82", &out));
    if (isValid(932)) {
        try expectEqualStrings("a", d.next(932, "a\x82", &out));
        try expectEqualStrings("\u{3042}b", d.next(932, "\xA0b", &out));
    }
    try std.testing.expectEqual('\u{263A}', glyphIn(437, 1));
    try std.testing.expectEqual('\u{2190}', glyphIn(utf8, 0x1B));
}
