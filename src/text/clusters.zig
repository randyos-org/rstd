//! Characters as a reader counts them: grapheme clusters, a letter with its
//! combining marks, a flag, an emoji with a skin tone, a selector or others
//! joined to it. Where they break is libghostty-vt's answer
//! (`vt.width.cluster`), as in the terminal's cells; a build without it
//! (`-Dvt`) takes each code point as a character.

const std = @import("std");
const rstd = @import("rstd");
const ghostty = @import("../vt/ghostty.zig");
const width = rstd.vt.width;
const Buffer = rstd.text.Buffer;

/// Whether clusters of several code points are known.
pub const available = ghostty.available;

/// The most code points taken as one character; more marks begin another.
const max_codepoints = 128;

const Codepoint = struct { value: ?u21, len: usize };

/// The code point `text` begins with, or null for bytes that are none, as
/// many as `Buffer.nextChar` passes.
fn codepoint(text: []const u8) Codepoint {
    var n: usize = 1;
    while (n < @min(text.len, 4) and text[n] & 0xc0 == 0x80) n += 1;
    const whole = (std.unicode.utf8ByteSequenceLength(text[0]) catch 0) == n;
    return .{ .value = if (whole) std.unicode.utf8Decode(text[0..n]) catch null else null, .len = n };
}

/// The bytes of the character `text` begins with, 0 for no text.
pub fn first(text: []const u8) usize {
    if (text.len < 2) return text.len;
    if (text[0] < 0x80 and text[1] < 0x80) return if (text[0] == '\r' and text[1] == '\n') 2 else 1;
    if (!available) return codepoint(text).len;
    var points: [max_codepoints]u32 = undefined;
    var ends: [max_codepoints]usize = undefined;
    var n: usize = 0;
    var at: usize = 0;
    // most characters are of few code points
    for ([_]usize{ 8, max_codepoints }) |most| {
        while (n < most and at < text.len) {
            const cp = codepoint(text[at..]);
            // nothing joins a control character or bytes that are not text
            const value = cp.value orelse break;
            if (value < 0x20 or (value >= 0x7f and value < 0xa0)) break;
            at += cp.len;
            points[n] = value;
            ends[n] = at;
            n += 1;
        }
        if (n == 0) return codepoint(text).len;
        const len = width.cluster(points[0..n]).len;
        if (len < n or n < most) return ends[len - 1];
    }
    return ends[n - 1];
}

/// Where the character before `at` in `text` begins, `text` beginning with
/// one; 0 stays.
pub fn before(text: []const u8, at: usize) usize {
    var o: usize = 0;
    while (true) {
        const end = o + first(text[o..]);
        if (end >= at or end == o) return o;
        o = end;
    }
}

/// The end of the character that begins at `offset`; the end stays.
pub fn endOf(buf: *const Buffer, offset: u64) u64 {
    const chunk = buf.chunkAt(offset);
    if (chunk.len == 0) return buf.len();
    if (chunk.len > 1 and chunk[0] < 0x80 and chunk[1] < 0x80) return offset + first(chunk[0..2]);
    var bytes: [max_codepoints * 4]u8 = undefined;
    for ([_]usize{ 32, bytes.len }) |size| {
        const n = buf.read(offset, bytes[0..size]);
        const len = first(bytes[0..n]);
        // what was read may end within a code point that belongs to it
        if (n < size or len + 4 <= n) return offset + len;
    }
    return offset + first(&bytes);
}

/// An offset at or before `offset` where a character begins for sure:
/// after a control character or between two of ASCII.
fn sureStart(buf: *const Buffer, offset: u64) u64 {
    var o = offset;
    const len = buf.len();
    while (o > 0) : (o -= 1) {
        const b = buf.byteAt(o - 1);
        if (b >= 0x80) continue;
        const after: u8 = if (o < len) buf.byteAt(o) else 0;
        if (b == '\r' and after == '\n') continue;
        if (b < 0x20 or b == 0x7f or after < 0x80) return o;
    }
    return 0;
}

/// The first place after `offset` where a character ends; the end stays.
pub fn next(buf: *const Buffer, offset: u64) u64 {
    if (offset >= buf.len()) return buf.len();
    var o = sureStart(buf, offset);
    while (o <= offset) o = endOf(buf, o);
    return o;
}

/// The last place before `offset` where a character begins; the start
/// stays.
pub fn prev(buf: *const Buffer, offset: u64) u64 {
    const at = @min(offset, buf.len());
    return if (at == 0) 0 else floor(buf, at - 1);
}

/// Where the character `offset` is in begins: `offset` itself between two.
pub fn floor(buf: *const Buffer, offset: u64) u64 {
    if (offset >= buf.len()) return buf.len();
    var o = sureStart(buf, offset);
    while (true) {
        const end = endOf(buf, o);
        if (end > offset) return o;
        o = end;
    }
}

/// Where the character `offset` is in ends: `offset` itself between two.
pub fn ceil(buf: *const Buffer, offset: u64) u64 {
    return if (floor(buf, offset) == offset) offset else next(buf, offset);
}
