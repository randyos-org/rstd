//! Tests: a combining mark advances nothing and is drawn over the character
//! before it, whether the font gives it an advance of its own or none.

const std = @import("std");
const rstd = @import("rstd");
const font = rstd.rgl.font.cache;
const marks = @import("../marks.zig");
const write = rstd.rgl.font.sfnt.write;

const testing = std.testing;

fn box(comptime x0: i16, comptime x1: i16, comptime y0: i16, comptime y1: i16) [4]write.Point {
    return .{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } };
}

/// Letters 600 units wide; an acute the width of a letter, inked in its
/// middle, as monospaced fonts draw marks; and a tilde of no advance,
/// inked right of its pen, as some fonts draw marks they place by `GPOS`.
fn markFont() ![]u8 {
    const letter = box(0, 600, 0, 500);
    const acute = box(250, 350, 600, 700);
    const tilde = box(100, 300, 600, 700);
    return write.write(testing.allocator, .{
        .names = .{ .family = "Marks", .unique = "Marks", .full = "Marks", .version = "Version 1.0", .postscript = "Marks" },
        .ascent = 750,
        .descent = 250,
        .glyphs = &.{
            .{ .name = ".notdef", .advance = 600, .contours = &.{}, .codepoints = &.{} },
            .{ .name = "letter", .advance = 600, .contours = &.{&letter}, .codepoints = &.{ 'a', 'b', ' ' } },
            .{ .name = "acute", .advance = 600, .contours = &.{&acute}, .codepoints = &.{0x301} },
            .{ .name = "tilde", .advance = 0, .contours = &.{&tilde}, .codepoints = &.{0x303} },
        },
    });
}

/// Where the middle of piece `i`'s pixels is, its pen at the advances
/// before it.
fn middleOf(run: font.Run, i: usize) f32 {
    var pen: f32 = 0;
    for (run.pieces[0..i]) |p| pen += p.advance;
    const p = run.pieces[i];
    return pen + p.offset.x + p.subrect.size().x / 2;
}

test "font cache: a combining mark over the character before it" {
    if (!marks.isMark(0x301)) return error.SkipZigTest;
    try testing.expect(marks.isMark(0x20DD));
    try testing.expect(!marks.isMark('a'));
    // a joiner and a selector are not marks that draw
    try testing.expect(!marks.isMark(0x200D));
    try testing.expect(!marks.isMark(0xFE0F));

    const data = try markFont();
    defer testing.allocator.free(data);
    var cache: font.Cache = .init(testing.allocator);
    defer cache.deinit();
    const tag = try cache.tagFromData(data);
    // 100 pixels an em: letters 60 pixels wide
    for ([_]bool{ true, false }) |whole| {
        for ([_][]const u8{ "a\u{301}b", "a\u{303}b" }) |s| {
            const run = try cache.runFromString(tag, 75, 0, 0, .{ .whole_pixel_advance = whole }, s);
            try testing.expectEqual(3, run.pieces.len);
            try testing.expectEqual(0, run.pieces[1].advance);
            try testing.expectEqual(120, run.dim.x);
            try testing.expectApproxEqAbs(30, middleOf(run, 1), 1);
        }
        // a mark first in a run goes over a space's width before it
        const lone = try cache.runFromString(tag, 75, 0, 0, .{ .whole_pixel_advance = whole }, "\u{303}");
        try testing.expectEqual(0, lone.dim.x);
        try testing.expectApproxEqAbs(-30, middleOf(lone, 0), 1);
        // the byte after the letter and its mark is where the next letter starts
        try testing.expectEqual(3, try cache.charPosFromX(tag, 75, 0, 0, .{ .whole_pixel_advance = whole }, "a\u{301}b", 60));
    }
}
