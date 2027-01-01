//! UTF-16 as programs write it, in pieces that may part a surrogate pair, as
//! UTF-8.
const std = @import("std");

const Utf16 = @This();

/// A high surrogate whose other half is still to come.
high: ?u16 = null,

/// The most bytes `n` units make, a half kept from before included.
pub fn maxBytes(n: usize) usize {
    return 3 * n + 3;
}

/// `units` as UTF-8 in `out`, which holds `maxBytes` of them; half a pair is
/// U+FFFD, but for one at the end, which is kept for the next piece.
pub fn next(self: *Utf16, units: []align(1) const u16, out: []u8) []const u8 {
    var n: usize = 0;
    for (units) |u| {
        if (self.high) |h| {
            self.high = null;
            if (std.unicode.utf16IsLowSurrogate(u)) {
                n += encode(0x10000 + (@as(u21, h - 0xD800) << 10 | (u - 0xDC00)), out[n..]);
                continue;
            }
            n += encode(std.unicode.replacement_character, out[n..]);
        }
        if (std.unicode.utf16IsHighSurrogate(u)) {
            self.high = u;
        } else {
            n += encode(if (std.unicode.utf16IsLowSurrogate(u)) std.unicode.replacement_character else u, out[n..]);
        }
    }
    return out[0..n];
}

fn encode(char: u21, out: []u8) usize {
    // no surrogate reaches here, and nothing is past U+10FFFF
    return std.unicode.utf8Encode(char, out) catch unreachable;
}

test "a pair parted between two writes, and halves of pairs" {
    var u: Utf16 = .{};
    var out: [maxBytes(4)]u8 = undefined;
    try std.testing.expectEqualStrings("a", u.next(&.{ 'a', 0xD83D }, &out));
    try std.testing.expectEqualStrings("\u{1F600}b", u.next(&.{ 0xDE00, 'b' }, &out));
    try std.testing.expectEqualStrings("\u{FFFD}\u{FFFD}", u.next(&.{ 0xDE00, 0xD83D, 0xD83D }, &out));
    try std.testing.expectEqualStrings("\u{FFFD}\u{20AC}", u.next(&.{0x20AC}, &out));
}
