//! The characters of a line that are not plain ASCII, for an editor to
//! mark: invisible ones (control characters but tab, no-break and other
//! odd spaces, zero-width and direction characters, a byte order mark,
//! variation selectors), bytes that are not UTF-8, and the other
//! characters outside ASCII.

const std = @import("std");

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
    .{ 0x00, 0x08 },     .{ 0x0b, 0x1f },     .{ 0x7f, 0xa0 },       .{ 0xad, 0xad },
    .{ 0x034f, 0x034f }, .{ 0x061c, 0x061c }, .{ 0x115f, 0x1160 },   .{ 0x17b4, 0x17b5 },
    .{ 0x180b, 0x180e }, .{ 0x2000, 0x200f }, .{ 0x2028, 0x202f },   .{ 0x205f, 0x206f },
    .{ 0x3000, 0x3000 }, .{ 0x3164, 0x3164 }, .{ 0xfe00, 0xfe0f },   .{ 0xfeff, 0xfeff },
    .{ 0xffa0, 0xffa0 }, .{ 0xfff0, 0xfffb }, .{ 0xe0000, 0xe007f }, .{ 0xe0100, 0xe01ef },
};

/// The kind of code point `c`; null for plain ASCII (tab included).
pub fn kindOf(c: u21) ?Kind {
    for (invisible) |r| if (c >= r[0] and c <= r[1]) return .invisible;
    if (c < 0x80) return null;
    return .other;
}

/// Appends the marks of `line`, in order, to `out`; a run of invalid bytes
/// is one mark.
pub fn find(gpa: Allocator, line: []const u8, out: *std.ArrayList(Mark)) Allocator.Error!void {
    var i: usize = 0;
    while (i < line.len) {
        const b = line[i];
        if ((b >= 0x20 and b < 0x7f) or b == '\t') {
            i += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(b) catch 0;
        const c: ?u21 = if (n != 0 and i + n <= line.len) std.unicode.utf8Decode(line[i..][0..n]) catch null else null;
        if (c) |cp| {
            if (kindOf(cp)) |k| try out.append(gpa, .{ .min = i, .max = i + n, .kind = k });
            i += n;
            continue;
        }
        if (out.items.len != 0 and out.items[out.items.len - 1].kind == .invalid and out.items[out.items.len - 1].max == i) {
            out.items[out.items.len - 1].max += 1;
        } else try out.append(gpa, .{ .min = i, .max = i + 1, .kind = .invalid });
        i += 1;
    }
}
