const std = @import("std");
const rstd = @import("rstd");
const width = rstd.vt.width;

const testing = std.testing;

test "vt width: a code point's cells and whether it draws" {
    const cases = [_]struct { u21, u2, bool }{
        .{ 'A', 1, false },
        .{ 0x4e00, 2, false }, // CJK ideograph
        .{ 0x20000, 2, false }, // CJK ideograph, Extension B
        .{ 0xac00, 2, false }, // Hangul syllable
        .{ 0xff21, 2, false }, // fullwidth A
        .{ 0xff76, 1, false }, // halfwidth katakana
        .{ 0x0301, 0, false }, // combining acute: draws over its letter
        .{ 0x20e3, 0, false }, // combining enclosing keycap
        .{ 0x200d, 0, true }, // zero width joiner
        .{ 0x200b, 0, true }, // zero width space
        .{ 0xfe0f, 0, true }, // VS16
        .{ 0xe0067, 0, true }, // a tag
        .{ 0x1f600, 2, false }, // emoji, emoji presentation by default
        .{ 0x2764, 1, false }, // heart, text presentation by default
        .{ 0x00b1, 1, false }, // ambiguous: narrow
        .{ 0x2500, 1, false }, // box drawing: ambiguous, narrow
    };
    for (cases) |c| {
        const p = width.props(c[0]);
        try testing.expectEqual(c[1], p.width);
        try testing.expectEqual(c[2], p.ignorable);
    }
}
