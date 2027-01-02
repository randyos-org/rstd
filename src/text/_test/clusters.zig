//! Tests: characters of several code points passed whole, from within them
//! too, and what counts columns and breaks lines keeping them whole.

const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const clusters = text.clusters;

const flag = "\u{1f1eb}\u{1f1f7}";
const thumb = "\u{1f44d}\u{1f3fd}";
const family = "\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}";
const keycap = "1\u{fe0f}\u{20e3}";
const accent = "e\u{301}";

test "text: the first character's bytes" {
    try testing.expectEqual(@as(usize, 0), clusters.first(""));
    try testing.expectEqual(@as(usize, 1), clusters.first("ab"));
    try testing.expectEqual(@as(usize, 2), clusters.first("\r\nab"));
    try testing.expectEqual(@as(usize, 3), clusters.first("\u{4e2d}\u{4e2d}"));
    // not UTF-8, and a sequence cut at the end
    try testing.expectEqual(@as(usize, 1), clusters.first("\xff\xfe"));
    try testing.expectEqual(@as(usize, 2), clusters.first("\xe2\x82"));
    try testing.expectEqual(@as(usize, 1), clusters.first("\x01\u{301}"));
    if (!clusters.available) return;
    for ([_][]const u8{ flag, thumb, family, keycap, accent, "\u{2764}\u{fe0f}" }) |s| {
        try testing.expectEqual(s.len, clusters.first(s));
    }
}

test "text: characters passed whole both ways" {
    if (!clusters.available) return;
    const parts = [_][]const u8{ "a", flag, flag, thumb, "b", accent, family, keycap, "\n", accent, "\u{4e2d}", "\u{4e2d}", "z" };
    var b = try Buffer.initText(testing.allocator, "");
    defer b.deinit();
    // each part a piece of its own, and each code point of a flag
    for (parts) |p| try b.replace(.{ .min = b.len(), .max = b.len() }, p);
    var at: u64 = 0;
    for (parts) |p| {
        const end = at + p.len;
        try testing.expectEqual(end, clusters.next(&b, at));
        try testing.expectEqual(at, clusters.prev(&b, end));
        for (at + 1..end) |inside| {
            try testing.expectEqual(end, clusters.next(&b, inside));
            try testing.expectEqual(at, clusters.prev(&b, inside));
            try testing.expectEqual(at, clusters.floor(&b, inside));
            try testing.expectEqual(end, clusters.ceil(&b, inside));
        }
        try testing.expectEqual(at, clusters.floor(&b, at));
        try testing.expectEqual(at, clusters.ceil(&b, at));
        at = end;
    }
    try testing.expectEqual(b.len(), clusters.next(&b, b.len()));
    try testing.expectEqual(@as(u64, 0), clusters.prev(&b, 0));
}

test "text: a character of more code points than are read at once" {
    if (!clusters.available) return;
    const marks: [40][2]u8 = @splat("\u{301}".*);
    var b = try Buffer.initText(testing.allocator, "xe" ++ @as([80]u8, @bitCast(marks)) ++ "y");
    defer b.deinit();
    try testing.expectEqual(@as(u64, 82), clusters.next(&b, 1));
    try testing.expectEqual(@as(u64, 1), clusters.prev(&b, 82));
}

test "text: the character before a place in a string" {
    try testing.expectEqual(@as(usize, 0), clusters.before("", 0));
    try testing.expectEqual(@as(usize, 1), clusters.before("a\u{e9}b", 3));
    if (!clusters.available) return;
    const s = "a" ++ family ++ "b";
    try testing.expectEqual(@as(usize, 1), clusters.before(s, 1 + family.len));
    try testing.expectEqual(1 + family.len, clusters.before(s, s.len));
}

test "text: columns and rows keep a character whole" {
    if (!clusters.available) return;
    // columns count code points: the family is columns 1 to 6
    var b = try Buffer.initText(testing.allocator, "a" ++ family ++ "b\nabcdefgh");
    defer b.deinit();
    const end = 1 + family.len;
    try testing.expectEqual(@as(u64, 6), text.columns.of(&b, end, 4));
    try testing.expectEqual(@as(u64, 1), text.columns.offsetOn(&b, 0, 2, 4));
    try testing.expectEqual(@as(u64, end), text.columns.offsetOn(&b, 0, 5, 4));

    // no row of three columns can hold it, and it is not cut
    var starts: std.ArrayList(u64) = .empty;
    defer starts.deinit(testing.allocator);
    try text.wrap.rowStarts(testing.allocator, "a" ++ family ++ "b", 3, 4, &starts);
    try testing.expectEqualSlices(u64, &.{ 1, end }, starts.items);

    // a column selection grown from the keyboard passes it in one step
    try b.setSelections(&.{.at(1)}, 0);
    var mode: text.cursors.ColumnMode = .start(&b, 4);
    try mode.step(testing.allocator, &b, .right, 4);
    try testing.expectEqual(@as(u64, end), b.primarySelection().cursor);
    try mode.step(testing.allocator, &b, .left, 4);
    try testing.expectEqual(@as(u64, 1), b.primarySelection().cursor);
}
