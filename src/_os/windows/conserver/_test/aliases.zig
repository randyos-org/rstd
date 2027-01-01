//! What a line stands for, by the macros of its program.
const std = @import("std");
const Aliases = @import("../Aliases.zig");

const L = std.unicode.utf8ToUtf16LeStringLiteral;
const gpa = std.testing.allocator;

fn expectExpands(a: *const Aliases, line: [:0]const u16, want: ?[:0]const u16) !void {
    const got = try a.expand(gpa, L("X.exe"), line);
    defer if (got) |g| gpa.free(g);
    if (want) |w| try std.testing.expectEqualSlices(u16, w, got.?) else try std.testing.expectEqual(null, got);
}

test "conserver aliases: words put in, several lines, and none" {
    var a: Aliases = .{};
    defer a.deinit(gpa);
    try a.set(gpa, L("x.EXE"), L("Go"), L("cd $1$Tdir $* $g out $$ $9 $"));
    try a.set(gpa, L("x.exe"), L("ls"), L("dir"));
    try expectExpands(&a, L("go  a b  c"), L("cd a\r\ndir a b  c > out $$  $\r\n"));
    try expectExpands(&a, L("GO"), L("cd \r\ndir  > out $$  $\r\n"));
    try expectExpands(&a, L("ls x"), L("dir\r\n"));
    try expectExpands(&a, L(" ls"), null);
    try expectExpands(&a, L(""), null);
    try a.set(gpa, L("x.exe"), L("LS"), L(""));
    try expectExpands(&a, L("ls"), null);
    try std.testing.expectEqual(1, a.programs.items.len);
}
