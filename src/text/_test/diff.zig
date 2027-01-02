const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const diff = text.diff;

test "text diff: lines split with their line feeds" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ls = try diff.split(arena.allocator(), "a\r\nb\nc");
    try testing.expectEqual(@as(usize, 3), ls.len);
    try testing.expectEqualStrings("a\r\n", ls[0]);
    try testing.expectEqualStrings("c", ls[2]);
    try testing.expectEqual(@as(usize, 0), (try diff.split(arena.allocator(), "")).len);
}

test "text diff: the regions of a change, an insertion and a deletion" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rs = try diff.regions(a, try diff.split(a, "a\nb\nc\nd\ne\n"), try diff.split(a, "a\nB\nc\nd\nx\ne\n"));
    try testing.expectEqual(@as(usize, 2), rs.len);
    try testing.expectEqual(diff.Region{ .old = 1, .old_len = 1, .new = 1, .new_len = 1 }, rs[0]);
    try testing.expectEqual(diff.Region{ .old = 4, .old_len = 0, .new = 4, .new_len = 1 }, rs[1]);
    const gone = try diff.regions(a, try diff.split(a, "a\nb\nc\n"), try diff.split(a, "a\nc\n"));
    try testing.expectEqual(diff.Region{ .old = 1, .old_len = 1, .new = 1, .new_len = 0 }, gone[0]);
    try testing.expectEqual(@as(usize, 0), (try diff.regions(a, try diff.split(a, "x\n"), try diff.split(a, "x\n"))).len);
}

test "text diff: the fewest lines changed where lines move" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Myers' paper's example, by letters: five edits
    const rs = try diff.regions(a, try diff.split(a, "a\nb\nc\na\nb\nb\na\n"), try diff.split(a, "c\nb\na\nb\na\nc\n"));
    var edits: usize = 0;
    for (rs) |r| edits += r.old_len + r.new_len;
    try testing.expectEqual(@as(usize, 5), edits);
}

test "text diff: unified as diff -u writes it, hunks joined or apart by their context" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // apart: more than six lines between
    try testing.expectEqualStrings(
        "@@ -1,4 +1,4 @@\n-1\n+one\n 2\n 3\n 4\n@@ -9,4 +9,4 @@\n 9\n 10\n 11\n-12\n+twelve\n",
        try diff.unified(a, "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n", "one\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\ntwelve\n", 3),
    );
    // joined
    try testing.expectEqualStrings(
        "@@ -2,7 +2,7 @@\n 2\n 3\n 4\n-5\n+five\n 6\n 7\n-8\n+eight\n",
        try diff.unified(a, "1\n2\n3\n4\n5\n6\n7\n8\n", "1\n2\n3\n4\nfive\n6\n7\neight\n", 3),
    );
    // a new file; a last line given its line feed; a file emptied
    try testing.expectEqualStrings("@@ -0,0 +1,2 @@\n+a\n+b\n\\ No newline at end of file\n", try diff.unified(a, "", "a\nb", 3));
    try testing.expectEqualStrings("@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+a\n", try diff.unified(a, "a", "a\n", 3));
    try testing.expectEqualStrings("@@ -1,2 +0,0 @@\n-a\n-b\n", try diff.unified(a, "a\nb\n", "", 3));
    try testing.expectEqualStrings("", try diff.unified(a, "same\n", "same\n", 3));
}

test "text diff: some hunks taken, the others kept" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n";
    const new = "one\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n";
    try testing.expectEqualStrings(new, try diff.apply(a, old, new, 3, &.{ true, true }));
    try testing.expectEqualStrings(old, try diff.apply(a, old, new, 3, &.{ false, false }));
    try testing.expectEqualStrings("1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n", try diff.apply(a, old, new, 3, &.{ false, true }));
    // put back: all but the hunk taken
    try testing.expectEqualStrings("one\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n", try diff.apply(a, old, new, 3, &.{ true, false }));
}

test "text diff: past the cost, the lines between replaced whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var old: std.ArrayList(u8) = .empty;
    var new: std.ArrayList(u8) = .empty;
    try old.appendSlice(a, "head\n");
    try new.appendSlice(a, "head\n");
    for (0..diff.max_cost) |i| {
        try old.print(a, "o{d}\n", .{i});
        try new.print(a, "n{d}\n", .{i});
    }
    try old.appendSlice(a, "tail\n");
    try new.appendSlice(a, "tail\n");
    const rs = try diff.regions(a, try diff.split(a, old.items), try diff.split(a, new.items));
    try testing.expectEqual(@as(usize, 1), rs.len);
    try testing.expectEqual(diff.Region{ .old = 1, .old_len = diff.max_cost, .new = 1, .new_len = diff.max_cost }, rs[0]);
    try testing.expectEqualStrings(new.items, try diff.apply(a, old.items, new.items, 3, &.{true}));
}
