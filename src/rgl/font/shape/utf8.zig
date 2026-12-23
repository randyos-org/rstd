//! UTF-8 decoded a codepoint at a time, a wrong byte as one of its own.

const std = @import("std");

pub const Decoded = struct {
    /// Null for a byte that does not start valid UTF-8.
    codepoint: ?u21,
    size: u16,
};

/// The first codepoint of `s`, which is not empty.
pub fn decode(s: []const u8) Decoded {
    const invalid: Decoded = .{ .codepoint = null, .size = 1 };
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return invalid;
    if (n > s.len) return invalid;
    const cp = std.unicode.utf8Decode(s[0..n]) catch return invalid;
    return .{ .codepoint = cp, .size = n };
}
