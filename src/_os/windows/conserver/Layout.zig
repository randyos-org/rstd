//! A line being edited, laid out over the rows it takes: control characters
//! as `^` and a letter, tabs as spaces, and no character parted by the edge.
const std = @import("std");
const units = @import("units.zig");

const Layout = @This();
const Allocator = std.mem.Allocator;

/// The rows' text (UTF-8), one after the other.
text: std.ArrayList(u8) = .empty,
/// Where each starts in `text`.
starts: std.ArrayList(usize) = .empty,
cursor: Point = .{},
/// After the last character; its column is the width where that fills a row.
end: Point = .{},

pub const Point = struct { column: u16 = 0, row: u32 = 0 };

pub fn deinit(self: *Layout, gpa: Allocator) void {
    self.text.deinit(gpa);
    self.starts.deinit(gpa);
}

/// Lays out `line` from `column` of its first row on, with the cursor before
/// the unit `cursor`.
pub fn make(self: *Layout, gpa: Allocator, line: []const u16, cursor: usize, column: u16, width: u16) Allocator.Error!void {
    self.text.clearRetainingCapacity();
    self.starts.clearRetainingCapacity();
    try self.starts.append(gpa, 0);
    var at: Point = .{ .column = @min(column, width) };
    var i: usize = 0;
    var placed = false;
    while (i < line.len) {
        const g = units.at(line, i);
        var buf: [16]u8 = undefined;
        var piece: []const u8 = undefined;
        var cells = g.cells;
        switch (g.first) {
            '\t' => {
                const from = if (at.column == width) 0 else at.column;
                cells = @min(8 - from % 8, width - from);
                piece = "        "[0..cells];
            },
            0...8, 10...0x1F, 0x7F => |c| {
                buf[0..2].* = .{ '^', @intCast(c ^ 0x40) };
                piece = buf[0..2];
                cells = 2;
            },
            0x80...0x9F => {
                piece = "\u{FFFD}";
                cells = 1;
            },
            else => piece = "",
        }
        if (at.column + cells > width) {
            try self.starts.append(gpa, self.text.items.len);
            at = .{ .column = 0, .row = at.row + 1 };
        }
        if (i >= cursor and !placed) {
            self.cursor = at;
            placed = true;
        }
        if (piece.len != 0) {
            try self.text.appendSlice(gpa, piece);
        } else try self.appendUnits(gpa, line[i..][0..g.len]);
        // a window of one column has no room for a wide one
        at.column = @min(at.column + cells, width);
        i += g.len;
    }
    self.end = at;
    if (placed) return;
    // it is always after the last character, which takes a row of its own
    if (at.column == width) {
        try self.starts.append(gpa, self.text.items.len);
        at = .{ .column = 0, .row = at.row + 1 };
    }
    self.cursor = at;
}

fn appendUnits(self: *Layout, gpa: Allocator, line: []const u16) Allocator.Error!void {
    try self.text.ensureUnusedCapacity(gpa, line.len * 3);
    var it: std.unicode.Wtf16LeIterator = .init(line);
    while (it.nextCodepoint()) |cp| {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch {
            self.text.appendSliceAssumeCapacity("\u{FFFD}");
            continue;
        };
        self.text.appendSliceAssumeCapacity(buf[0..n]);
    }
}

pub fn rows(self: *const Layout) u32 {
    return @intCast(self.starts.items.len);
}

pub fn row(self: *const Layout, r: u32) []const u8 {
    const from = self.starts.items[r];
    return self.text.items[from..if (r + 1 < self.starts.items.len) self.starts.items[r + 1] else self.text.items.len];
}

test "conserver layout: rows, controls and the cursor" {
    const gpa = std.testing.allocator;
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    const expectEqual = std.testing.expectEqual;
    var l: Layout = .{};
    defer l.deinit(gpa);
    try l.make(gpa, L("ab\x01\tc"), 3, 1, 10);
    try std.testing.expectEqualStrings("ab^A   c", l.row(0));
    try expectEqual(Point{ .column = 5 }, l.cursor);
    try expectEqual(Point{ .column = 9 }, l.end);
    // a wide one goes to the next row whole
    try l.make(gpa, L("abc\u{4E00}d"), 3, 0, 4);
    try expectEqual(2, l.rows());
    try std.testing.expectEqualStrings("abc", l.row(0));
    try expectEqual(Point{ .column = 0, .row = 1 }, l.cursor);
    try expectEqual(Point{ .column = 3, .row = 1 }, l.end);
    // the cursor after a full row
    try l.make(gpa, L("abcd"), 4, 0, 4);
    try expectEqual(2, l.rows());
    try expectEqual(Point{ .column = 0, .row = 1 }, l.cursor);
    try expectEqual(Point{ .column = 4 }, l.end);
}
