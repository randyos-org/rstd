//! The sequence that gives what follows a look (SGR), for a host that puts
//! cells on a screen by itself.
const std = @import("std");
const cell = @import("cell.zig");

/// Room for any look's.
pub const max = 64;

/// Sets every part of `style`, whatever the look before it.
pub fn sequence(buf: *[max]u8, style: cell.Style) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    write(&w, style) catch unreachable;
    return w.buffered();
}

fn write(w: *std.Io.Writer, style: cell.Style) std.Io.Writer.Error!void {
    try w.writeAll("\x1b[0");
    const flags = [_]struct { bool, u8 }{
        .{ style.bold, '1' },  .{ style.faint, '2' },   .{ style.italic, '3' }, .{ style.underline, '4' },
        .{ style.blink, '5' }, .{ style.inverse, '7' }, .{ style.hidden, '8' }, .{ style.strike, '9' },
    };
    for (flags) |f| if (f[0]) try w.writeAll(&.{ ';', f[1] });
    try color(w, style.fg, 30);
    try color(w, style.bg, 40);
    try w.writeByte('m');
}

/// `base` is the first color's number: 30 for the text, 40 for what is
/// behind it.
fn color(w: *std.Io.Writer, c: cell.Color, base: u16) std.Io.Writer.Error!void {
    switch (c) {
        .default => {},
        .index => |i| if (i < 8) try w.print(";{d}", .{base + i}) else if (i < 16) try w.print(";{d}", .{base + 60 + i - 8}) else try w.print(";{d};5;{d}", .{ base + 8, i }),
        .rgb => |v| try w.print(";{d};2;{d};{d};{d}", .{ base + 8, v[0], v[1], v[2] }),
    }
}

test "vt sgr: colors and flags" {
    var buf: [max]u8 = undefined;
    const expect = std.testing.expectEqualStrings;
    try expect("\x1b[0m", sequence(&buf, .{}));
    try expect("\x1b[0;1;4;91;44m", sequence(&buf, .{ .fg = .{ .index = 9 }, .bg = .{ .index = 4 }, .bold = true, .underline = true }));
    try expect("\x1b[0;38;5;200;48;2;1;2;3m", sequence(&buf, .{ .fg = .{ .index = 200 }, .bg = .{ .rgb = .{ 1, 2, 3 } } }));
    // the longest fits
    const long: cell.Style = .{ .fg = .{ .rgb = @splat(255) }, .bg = .{ .rgb = @splat(255) }, .bold = true, .faint = true, .italic = true, .underline = true, .blink = true, .inverse = true, .hidden = true, .strike = true };
    try std.testing.expect(sequence(&buf, long).len < max);
}
