//! Tests of `../io.zig`.

const std = @import("std");
const rstd = @import("rstd");
const io = rstd.io;

test "io: files saved whole, in new folders or existing ones" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [128]u8 = undefined;
    const file = try std.mem.print(&buffer, ".zig-cache/tmp/{s}/a/b.txt", .{&tmp.sub_path});
    try std.testing.expectError(error.FileNotFound, io.save(std.testing.io, file, "one", .expect));
    try io.save(std.testing.io, file, "one", .make);
    try io.save(std.testing.io, file, "two", .expect);
    var read: [8]u8 = undefined;
    try std.testing.expectEqualStrings("two", try tmp.dir.readFile(std.testing.io, "a/b.txt", &read));
}
