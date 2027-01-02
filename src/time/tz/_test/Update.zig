//! Tests of `../Update.zig`.

const std = @import("std");
const rstd = @import("rstd");
const tz = rstd.time.tz;
const Update = tz.Update;

const testing = std.testing;

test "time zones: an update that fails says so, once" {
    var update: Update = .{ .gpa = testing.allocator, .io = testing.io, .file = null, .version = "2026f", .base_url = "http://" };
    update.start();
    defer update.stop();
    const outcome = while (true) {
        if (update.poll()) |it| break it;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    };
    try testing.expect(outcome == .failed);
    try testing.expectEqual(null, update.poll());
}

test "time zones: the server is asked once a day, and for each release" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [128]u8 = undefined;
    const file = try std.mem.print(&buffer, ".zig-cache/tmp/{s}/tzdata.zi", .{&tmp.sub_path});
    const now = std.Io.Clock.real.now(testing.io).toSeconds();
    // With an unreachable server, a failure shows that it was asked.
    for ([_]struct { i64, []const u8, bool }{ .{ 0, "2026f", false }, .{ 3600, "2026f", false }, .{ 3600, "2026e", true }, .{ 90000, "2026f", true }, .{ -3600, "2026f", true } }) |case| {
        const ago, const version, const asked = case;
        var stamp: [64]u8 = undefined;
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "tzdata.zi" ++ tz.constants.check_file_suffix, .data = try std.mem.print(&stamp, "{d} {s}\n", .{ now - ago, version }) });
        var update: Update = .{ .gpa = testing.allocator, .io = testing.io, .file = file, .version = "2026f", .base_url = "http://" };
        update.start();
        defer update.stop();
        const outcome = while (true) {
            if (update.poll()) |it| break it;
            try testing.io.sleep(.fromMilliseconds(1), .awake);
        };
        try testing.expectEqual(asked, outcome == .failed);
    }
}
