//! The 16-color attributes of the console functions (`FOREGROUND_RED` and
//! the like) and the looks of `rstd.vt`'s cells. The attributes' colors
//! order red and blue the other way round than the terminal's; 7 on 0 are
//! the terminal's own colors.
const std = @import("std");
const cell = @import("../../../vt/cell.zig");

pub const default: u16 = 0x07;
pub const default_popup: u16 = 0xF5;

/// `COMMON_LVB_REVERSE_VIDEO`, `_UNDERSCORE`, `_LEADING_BYTE`, `_TRAILING_BYTE`.
pub const reverse: u16 = 0x4000;
pub const underscore: u16 = 0x8000;
pub const leading: u16 = 0x0100;
pub const trailing: u16 = 0x0200;
/// All the bits there are: the colors, the ones above and the grid lines'.
pub const valid: u16 = 0xDFFF;

const intensity: u16 = 0x08;

/// Windows' colors 0 to 15 as a new console has them (`COLORREF`).
pub const colors = [16]u32{
    0x0C0C0C, 0xDA3700, 0x0EA113, 0xDD963A, 0x1F0FC5, 0x981788, 0x009CC1, 0xCCCCCC,
    0x767676, 0xFF783B, 0x0CC616, 0xD6D661, 0x5648E7, 0x9E00B4, 0xA5F1F9, 0xF2F2F2,
};

/// The other order's number of color `i` of 16.
fn swapped(i: u16) u16 {
    return (i & 0b1010) | (i & 1) << 2 | (i >> 2 & 1);
}

pub fn fromStyle(style: cell.Style) u16 {
    var a = index(style.fg, default & 0xF) | index(style.bg, default >> 4) << 4;
    const dim = switch (style.fg) {
        .default => true,
        .index => |i| i < 8,
        .rgb => false,
    };
    if (style.bold and dim) a |= intensity;
    if (style.inverse) a |= reverse;
    if (style.underline) a |= underscore;
    return a;
}

fn index(color: cell.Color, other: u16) u16 {
    return switch (color) {
        .default => other,
        .index => |i| if (i < 16) swapped(i) else nearest(cell.paletteRgb(i)),
        .rgb => |c| nearest(c),
    };
}

/// The color of Windows' 16 closest to `rgb`.
fn nearest(rgb: [3]u8) u16 {
    var best: u16 = 0;
    var least: u32 = std.math.maxInt(u32);
    for (colors, 0..) |color, i| {
        var distance: u32 = 0;
        for (rgb, 0..) |v, k| {
            const d = @as(i32, v) - @as(u8, @truncate(color >> @intCast(8 * k)));
            distance += @intCast(d * d);
        }
        if (distance >= least) continue;
        least = distance;
        best = @intCast(i);
    }
    return best;
}

pub const max_sequence = 24;

/// The sequence that gives what follows the look of `attributes`. The grid
/// lines have none.
pub fn sequence(buf: *[max_sequence]u8, attributes: u16) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    writeSequence(&w, attributes) catch unreachable;
    return w.buffered();
}

fn writeSequence(w: *std.Io.Writer, attributes: u16) std.Io.Writer.Error!void {
    try w.writeAll("\x1b[0");
    if (attributes & reverse != 0) try w.writeAll(";7");
    if (attributes & underscore != 0) try w.writeAll(";4");
    const fg = attributes & 0xF;
    const bg = attributes >> 4 & 0xF;
    if (fg != default & 0xF) try w.print(";{d}", .{code(fg)});
    if (bg != default >> 4) try w.print(";{d}", .{code(bg) + 10});
    try w.writeByte('m');
}

fn code(color: u16) u16 {
    const i = swapped(color);
    return if (i < 8) 30 + i else 90 + i - 8;
}

test "conserver attributes: there and back" {
    var buf: [max_sequence]u8 = undefined;
    try std.testing.expectEqualStrings("\x1b[0m", sequence(&buf, default));
    try std.testing.expectEqualStrings("\x1b[0;7;4;91;104m", sequence(&buf, 0xC09C));
    try std.testing.expectEqual(default, fromStyle(.{}));
    try std.testing.expectEqual(0x0F, fromStyle(.{ .bold = true }));
    try std.testing.expectEqual(0x1C, fromStyle(.{ .fg = .{ .index = 1 }, .bg = .{ .index = 4 }, .bold = true }));
    try std.testing.expectEqual(0x0C, fromStyle(.{ .fg = .{ .rgb = .{ 250, 60, 70 } } }));
}
