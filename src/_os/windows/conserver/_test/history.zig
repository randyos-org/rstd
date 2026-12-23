//! Which line a key brings back, and whose lines a program finds.
const std = @import("std");
const Histories = @import("../Histories.zig");
const History = @import("../History.zig");

const L = std.unicode.utf8ToUtf16LeStringLiteral;
const expect = std.testing.expect;
const gpa = std.testing.allocator;

fn expectLine(want: [:0]const u16, got: []const u16) !void {
    try std.testing.expectEqualSlices(u16, want, got);
}

test "conserver history: back and forth" {
    var h: History = .{ .max = 3 };
    defer h.deinit(gpa);
    for ([_][:0]const u16{ L("a"), L("b"), L("b"), L("c"), L("d") }) |l| try h.add(gpa, l, false);
    try std.testing.expectEqual(3, h.lines.items.len);
    try expect(!h.atFirst() and h.atLast());
    try expectLine(L("d"), h.previous());
    try expectLine(L("c"), h.previous());
    try expectLine(L("b"), h.previous());
    try expect(h.atFirst());
    try expectLine(L("c"), h.next());
    // entered as it was, the next one is the one after it
    try h.add(gpa, L("c"), false);
    try expectLine(L("c"), h.previous());
    try expectLine(L("d"), h.next());
    try expectLine(L("c"), h.go(100));
}

test "conserver history: found by its beginning, and kept once" {
    var h: History = .{ .max = 9 };
    defer h.deinit(gpa);
    for ([_][:0]const u16{ L("dir x"), L("copy"), L("dir y"), L("copy"), L("dir x") }) |l| try h.add(gpa, l, true);
    try std.testing.expectEqual(3, h.lines.items.len);
    try expectLine(L("dir x"), h.go(@intCast(h.find(L("dir"), false).?)));
    try expectLine(L("dir y"), h.go(@intCast(h.find(L("dir"), false).?)));
    try std.testing.expectEqual(null, h.find(L("type"), false));
    try std.testing.expectEqual(null, h.find(L("dir"), true));
    h.empty(gpa);
    try expectLine(L(""), h.previous());
}

test "conserver history: a program finds that of its last run" {
    var all: Histories = .{ .count = 2 };
    defer all.deinit(gpa);
    try all.add(gpa, L("a.exe"), 1);
    try all.of(1).?.add(gpa, L("one"), false);
    try all.add(gpa, L("b.exe"), 2);
    // no third, while both are in use
    try all.add(gpa, L("c.exe"), 3);
    try std.testing.expectEqual(null, all.of(3));
    all.removeClient(1);
    all.removeClient(2);
    try all.add(gpa, L("A.EXE"), 4);
    try expectLine(L("one"), all.of(4).?.previous());
    try all.add(gpa, L("c.exe"), 5);
    try std.testing.expectEqual(2, all.list.items.len);
    try expect(all.ofExe(L("b.exe")) == null and all.ofExe(L("C.exe")) != null);
}
