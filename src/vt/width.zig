//! What a view drawing a screen's cells asks of one code point, and a host
//! that lays out text of a character (`cluster`): its cells
//! as libghostty-vt measures it alone (`ghostty_unicode_codepoint_width`;
//! a character of several code points takes the cells the screen gives
//! it), and whether it is default ignorable (a variation selector, a
//! joiner, a tag), which draws nothing, where a combining mark of no width
//! draws over its letter.

const ghostty = @import("ghostty.zig");

const c = ghostty.c;

pub const Props = struct {
    /// 0, 1 or 2.
    width: u2,
    ignorable: bool,
};

pub fn props(cp: u21) Props {
    ghostty.require();
    return .{ .width = @intCast(@min(c.ghostty_unicode_codepoint_width(cp), 2)), .ignorable = ignorable(cp) };
}

pub const Cluster = struct {
    /// Its code points, 1 at least.
    len: usize,
    /// 0, 1 or 2 cells.
    width: u2,
};

/// The first character of `text`, which has one: of several code points
/// where the screen makes them one (mode 2027, which `Screen` sets).
pub fn cluster(text: []const u32) Cluster {
    ghostty.require();
    var width: u8 = 0;
    const len = c.ghostty_unicode_grapheme_width(text.ptr, text.len, &width);
    return .{ .len = @max(len, 1), .width = @intCast(@min(width, 2)) };
}

/// Default_Ignorable_Code_Point of Unicode 18.0.0's DerivedCoreProperties.txt
/// (the copy in uucode 0.2.0, which libghostty-vt 1.1.0 links); taken
/// again from that file when libghostty-vt's Unicode changes, not edited.
const ignorable_ranges = [_][2]u21{
    .{ 0x00AD, 0x00AD },   .{ 0x034F, 0x034F }, .{ 0x061C, 0x061C },   .{ 0x115F, 0x1160 },
    .{ 0x17B4, 0x17B5 },   .{ 0x180B, 0x180F }, .{ 0x200B, 0x200F },   .{ 0x202A, 0x202E },
    .{ 0x2060, 0x206F },   .{ 0x3164, 0x3164 }, .{ 0xFE00, 0xFE0F },   .{ 0xFEFF, 0xFEFF },
    .{ 0xFFA0, 0xFFA0 },   .{ 0xFFF0, 0xFFF8 }, .{ 0x1BCA0, 0x1BCA3 }, .{ 0x1D173, 0x1D17A },
    .{ 0xE0000, 0xE0FFF },
};

fn ignorable(cp: u21) bool {
    for (ignorable_ranges) |r| {
        if (cp < r[0]) return false;
        if (cp <= r[1]) return true;
    }
    return false;
}
