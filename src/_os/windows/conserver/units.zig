//! UTF-16 text by the characters a person sees, as the screen has them, and
//! by the words that Ctrl with an arrow key goes over.
const std = @import("std");
const rstd = @import("rstd");
const width = rstd.vt.width;

pub const Glyph = struct {
    /// Its units, 1 at least.
    len: usize,
    /// Its code point, or the first of several.
    first: u21,
    /// Its cells: 0, 1 or 2.
    cells: u16,
};

/// The character at `i`, which is in `text`.
pub fn at(text: []const u16, i: usize) Glyph {
    if (text[i] < 0x7F and (i + 1 == text.len or text[i + 1] < 0x7F)) return .{ .len = 1, .first = text[i], .cells = 1 };
    // more code points than that are parted, as they are nothing to see
    var points: [32]u32 = undefined;
    var ends: [points.len]usize = undefined;
    var n: usize = 0;
    var end = i;
    while (end < text.len and n < points.len) : (n += 1) {
        points[n], const len = decode(text[end..]);
        end += len;
        ends[n] = end;
    }
    const c = width.cluster(points[0..n]);
    return .{ .len = ends[c.len - 1] - i, .first = @intCast(points[0]), .cells = c.width };
}

fn decode(text: []const u16) struct { u32, usize } {
    if (std.unicode.utf16IsHighSurrogate(text[0]) and text.len > 1 and std.unicode.utf16IsLowSurrogate(text[1]))
        return .{ 0x10000 + ((@as(u32, text[0]) & 0x3FF) << 10 | (text[1] & 0x3FF)), 2 };
    return .{ if (std.unicode.isSurrogateCodepoint(text[0])) 0xFFFD else text[0], 1 };
}

/// Where the character after the one at `i` starts.
pub fn next(text: []const u16, i: usize) usize {
    return if (i < text.len) i + at(text, i).len else text.len;
}

/// Where the character before `i` starts.
pub fn previous(text: []const u16, i: usize) usize {
    var from: usize = 0;
    var last: usize = 0;
    while (from < i) {
        last = from;
        from = next(text, from);
    }
    return last;
}

/// The start of the word before `i`: over spaces, then over one kind of
/// character.
pub fn previousWord(text: []const u16, i: usize) usize {
    if (i == 0) return 0;
    var p = i - 1;
    while (p != 0 and text[p] == ' ') p -= 1;
    const kind = isSpace(text[p]);
    while (p != 0 and isSpace(text[p - 1]) == kind) p -= 1;
    return p;
}

/// The start of the word after `i`: over one kind of character, then over
/// spaces.
pub fn nextWord(text: []const u16, i: usize) usize {
    if (i >= text.len) return text.len;
    const kind = isSpace(text[i]);
    var p = i + 1;
    while (p != text.len and isSpace(text[p]) == kind) p += 1;
    while (p != text.len and text[p] == ' ') p += 1;
    return p;
}

fn isSpace(unit: u16) bool {
    return unit == ' ';
}

test "conserver units: characters and words" {
    const expectEqual = std.testing.expectEqual;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    const text = L("ae\u{301}\u{1F468}\u{200D}\u{1F469}\u{4E00}b");
    const starts = [_]usize{ 0, 1, 3, 8, 9, 10 };
    const cells = [_]u16{ 1, 1, 2, 2, 1 };
    for (cells, starts[0..5], starts[1..]) |n, a, b| {
        try expectEqual(n, at(text, a).cells);
        try expectEqual(b, next(text, a));
        try expectEqual(a, previous(text, b));
    }
    const words = L("one  two/x three");
    try expectEqual(5, nextWord(words, 0));
    try expectEqual(11, nextWord(words, 5));
    try expectEqual(16, nextWord(words, 11));
    try expectEqual(11, previousWord(words, 16));
    try expectEqual(5, previousWord(words, 11));
    try expectEqual(0, previousWord(words, 5));
}
