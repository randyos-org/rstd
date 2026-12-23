const std = @import("std");
const width = @import("../unicode/width.zig");

const testing = std.testing;

/// The cells of `c`'s width (1 or 2) as a terminal draws `c` alone.
fn cellsOf(c: []const u21) u2 {
    return width.Cluster.of(c[0], c[1..]).width();
}

test "vt width: a code point's cells, from Unicode's data" {
    try testing.expect(std.mem.startsWith(u8, width.version(), "Unicode "));
    const cases = [_]struct { u21, u2 }{
        .{ 'A', 1 },
        .{ 0x4e00, 2 }, // CJK ideograph
        .{ 0x20000, 2 }, // CJK ideograph, Extension B
        .{ 0xac00, 2 }, // Hangul syllable
        .{ 0xff21, 2 }, // fullwidth A
        .{ 0x3000, 2 }, // ideographic space
        .{ 0xff76, 1 }, // halfwidth katakana
        .{ 0x0301, 0 }, // combining acute
        .{ 0x200d, 0 }, // zero width joiner
        .{ 0x1f600, 2 }, // emoji, emoji presentation by default
        .{ 0x2764, 1 }, // heart, text presentation by default
        .{ 0x00b1, 1 }, // ambiguous: narrow, as Windows Terminal has it
        .{ 0x2500, 1 }, // box drawing: ambiguous, narrow in terminals
        .{ 0x00ad, 1 }, // soft hyphen
    };
    for (cases) |c| try testing.expectEqual(c[1], width.props(c[0]).width);
    try testing.expect(width.props(0xfe0f).ignorable);
    try testing.expect(!width.props(0x0301).ignorable);
}

test "vt width: a character of several code points" {
    // a combining mark adds nothing
    try testing.expectEqual(@as(u2, 1), cellsOf(&.{ 'e', 0x0301 }));
    // U+FE0F makes an emoji of text presentation wide
    try testing.expectEqual(@as(u2, 2), cellsOf(&.{ 0x2764, 0xfe0f }));
    // a flag: two regional indicators
    try testing.expectEqual(@as(u2, 2), cellsOf(&.{ 0x1f1ef, 0x1f1f5 }));
    // conjoining jamo: L V T as one syllable
    try testing.expectEqual(@as(u2, 2), cellsOf(&.{ 0x1100, 0x1161, 0x11a8 }));
    // a skin tone modifier
    try testing.expectEqual(@as(u2, 2), cellsOf(&.{ 0x1f44d, 0x1f3fd }));
    // a lone mark takes a cell
    try testing.expectEqual(@as(u2, 1), cellsOf(&.{0x0301}));
    var cl = width.Cluster.start(0x1f468);
    // ZWJ joins the next emoji, and a third regional indicator starts a flag
    try testing.expect(cl.join(0x200d) and cl.join(0x1f4bb));
    var flag = width.Cluster.start(0x1f1ef);
    try testing.expect(flag.join(0x1f1f5) and !flag.join(0x1f1fa));
    var a = width.Cluster.start('a');
    try testing.expect(!a.join('b'));
}
