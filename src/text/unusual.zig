//! The characters of a line that are not plain ASCII, for an editor to
//! mark: invisible ones (control characters but tab, no-break and other
//! odd spaces, zero-width and direction characters, a byte order mark,
//! variation selectors) but those that are part of an emoji, bytes that are not UTF-8, and the other
//! characters outside ASCII; and of these, which look like ASCII ones.

const std = @import("std");
const rstd = @import("rstd");
const clusters = rstd.text.clusters;
const lookalikes = @import("lookalikes.zig");
const width = rstd.vt.width;

const Allocator = std.mem.Allocator;

pub const Kind = enum {
    /// Takes no room, or looks like a space and is none.
    invisible,
    /// A byte that is not part of a UTF-8 sequence.
    invalid,
    /// Any other character outside ASCII.
    other,
};

/// The bytes `min` to `max` of a line.
pub const Mark = struct { min: usize, max: usize, kind: Kind };

/// The code points that are invisible, as ranges, first and last.
const invisible = [_][2]u21{
    .{ 0x00, 0x08 },       .{ 0x0b, 0x1f },       .{ 0x7f, 0xa0 },       .{ 0xad, 0xad },
    .{ 0x034f, 0x034f },   .{ 0x061c, 0x061c },   .{ 0x115f, 0x1160 },   .{ 0x1680, 0x1680 },
    .{ 0x17b4, 0x17b5 },   .{ 0x180b, 0x180f },   .{ 0x2000, 0x200f },   .{ 0x2028, 0x202f },
    .{ 0x205f, 0x206f },   .{ 0x2800, 0x2800 },   .{ 0x3000, 0x3000 },   .{ 0x3164, 0x3164 },
    .{ 0xfe00, 0xfe0f },   .{ 0xfeff, 0xfeff },   .{ 0xffa0, 0xffa0 },   .{ 0xfff0, 0xfffb },
    .{ 0x1bca0, 0x1bca3 }, .{ 0x1d173, 0x1d17a }, .{ 0xe0000, 0xe0fff },
};

/// The kind of code point `c`; null for plain ASCII (tab included).
pub fn kindOf(c: u21) ?Kind {
    for (invisible) |r| if (c >= r[0] and c <= r[1]) return .invisible;
    if (c < 0x80) return null;
    return .other;
}

/// Whether code point `c`, at `at` of the character `char` (`clusters`), is
/// part of how it is drawn: an emoji's selector, a joiner between what it
/// joins, the tags of a flag. False without libghostty-vt.
fn isDrawnPart(char: []const u8, at: usize, c: u21) bool {
    if (!clusters.available or at == 0) return false;
    const after = decodeAt(char, at + (std.unicode.utf8CodepointSequenceLength(c) catch return false));
    switch (c) {
        0x200d => return if (after) |a| width.props(a).width != 0 else false,
        0xfe0e, 0xfe0f => {
            var start = at - 1;
            while (start > 0 and char[start] & 0xc0 == 0x80) start -= 1;
            const base = decodeAt(char, start) orelse return false;
            // a digit has an emoji's look only in a keycap
            return hasBothLooks(base) and (base >= 0x80 or after == 0x20e3);
        },
        // the flags of a country's parts; tags elsewhere can hide text
        0xe0020...0xe007f => return std.mem.startsWith(u8, char, "\u{1f3f4}") and std.mem.endsWith(u8, char, "\u{e007f}"),
        else => return false,
    }
}

fn decodeAt(s: []const u8, at: usize) ?u21 {
    if (at >= s.len) return null;
    const n = std.unicode.utf8ByteSequenceLength(s[at]) catch return null;
    return if (at + n <= s.len) std.unicode.utf8Decode(s[at..][0..n]) catch null else null;
}

/// Whether `c` is drawn as text or as an emoji by the selector after it:
/// the selectors change the cells of such a character only.
fn hasBothLooks(c: u21) bool {
    return width.cluster(&.{ c, 0xfe0e }).width != width.cluster(&.{ c, 0xfe0f }).width;
}

/// Appends the marks of `line`, in order, to `out`; a run of invalid bytes
/// is one mark, and an emoji's selector or joiner is in the mark before it.
pub fn find(gpa: Allocator, line: []const u8, out: *std.ArrayList(Mark)) Allocator.Error!void {
    var i: usize = 0;
    // the character of one or more code points that `i` is in
    var start: usize = 0;
    var end: usize = 0;
    while (i < line.len) {
        if (i >= end) {
            start = i;
            end = i + clusters.first(line[i..]);
        }
        const b = line[i];
        if ((b >= 0x20 and b < 0x7f) or b == '\t') {
            i += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(b) catch 0;
        const c: ?u21 = if (n != 0 and i + n <= line.len) std.unicode.utf8Decode(line[i..][0..n]) catch null else null;
        if (c) |cp| {
            if (kindOf(cp)) |k| {
                // part of the character before it, and of its mark
                if (k != .invisible or !isDrawnPart(line[start..end], i - start, cp)) {
                    try out.append(gpa, .{ .min = i, .max = i + n, .kind = k });
                } else if (out.items.len != 0 and out.items[out.items.len - 1].max == i) out.items[out.items.len - 1].max = i + n;
            }
            i += n;
            continue;
        }
        if (out.items.len != 0 and out.items[out.items.len - 1].kind == .invalid and out.items[out.items.len - 1].max == i) {
            out.items[out.items.len - 1].max += 1;
        } else try out.append(gpa, .{ .min = i, .max = i + 1, .kind = .invalid });
        i += 1;
    }
}

/// Whether code point `c`, outside ASCII, looks like an ASCII character, by
/// Unicode's data of what is confused; ideographs, kana, hangul and emoji
/// do not.
pub fn looksAscii(c: u21) bool {
    return std.sort.binarySearch([2]u21, &lookalikes.ranges, c, struct {
        fn order(at: u21, r: [2]u21) std.math.Order {
            return if (at < r[0]) .lt else if (at > r[1]) .gt else .eq;
        }
    }.order) != null;
}

/// Whether the character `m` marks is of one code point that looks like ASCII.
fn markLooksAscii(line: []const u8, m: Mark) bool {
    const c = decodeAt(line, m.min) orelse return false;
    return m.max - m.min == (std.unicode.utf8CodepointSequenceLength(c) catch return false) and looksAscii(c);
}

fn isWordByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_';
}

fn hasLetter(s: []const u8) bool {
    for (s) |b| if (std.ascii.isAlphabetic(b)) return true;
    return false;
}

/// Leaves of `marks`, those of `line` as `find` gives them, the ones that
/// hide or mislead: the invisible and the invalid, and the characters that
/// look like ASCII ones, but not those within a word of another script,
/// which has a character that does not and no ASCII letter.
pub fn keepMisleading(line: []const u8, marks: *std.ArrayList(Mark)) void {
    const all = marks.items;
    var kept: usize = 0;
    var i: usize = 0;
    while (i < all.len) {
        if (all[i].kind != .other) {
            all[kept] = all[i];
            kept += 1;
            i += 1;
            continue;
        }
        // the marks `i` to `j` are in one word
        var start = all[i].min;
        while (start > 0 and isWordByte(line[start - 1])) start -= 1;
        var ascii = hasLetter(line[start..all[i].min]);
        var foreign = false;
        var j = i;
        while (true) {
            foreign = foreign or !markLooksAscii(line, all[j]);
            const next = if (j + 1 < all.len) all[j + 1].min else line.len;
            var end = all[j].max;
            while (end < next and isWordByte(line[end])) end += 1;
            ascii = ascii or hasLetter(line[all[j].max..end]);
            j += 1;
            if (j == all.len or end < next or all[j].kind != .other) break;
        }
        for (i..j) |n| if ((ascii or !foreign) and markLooksAscii(line, all[n])) {
            all[kept] = all[n];
            kept += 1;
        };
        i = j;
    }
    marks.shrinkRetainingCapacity(kept);
}
