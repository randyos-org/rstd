//! Tests of `../Zones.zig`.

const std = @import("std");
const rstd = @import("rstd");
const tz = rstd.time.tz;
const Zones = tz.Zones;
const Zone = tz.Zone;
const seconds = @import("unix.zig").seconds;

const testing = std.testing;

test "time zones: daylight saving time as it was, and as it will be" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const zones: Zones = try .builtIn(arena.allocator());
    const chicago: Zone = .{ .named = (try zones.find(arena.allocator(), "America/Chicago")).? };
    for ([_]struct { f64, f64 }{
        .{ seconds(1981, 11, 20, 6, 20, 49), -6 },
        // In 1981, daylight saving time began on the last Sunday of April.
        .{ seconds(1981, 4, 20, 0, 0, 0), -6 },
        .{ seconds(2012, 4, 20, 0, 0, 0), -5 },
        // The second before it begins, and the one at which it does.
        .{ seconds(2026, 3, 8, 7, 59, 59), -6 },
        .{ seconds(2026, 3, 8, 8, 0, 0), -5 },
        .{ seconds(2026, 11, 1, 6, 59, 59), -5 },
        .{ seconds(2026, 11, 1, 7, 0, 0), -6 },
        // By the rule alone.
        .{ seconds(9000, 7, 4, 0, 0, 0), -5 },
        .{ seconds(9000, 12, 25, 0, 0, 0), -6 },
        // Solar time, before there were zones.
        .{ seconds(1776, 7, 4, 0, 0, 0), -21036.0 / 3600.0 },
    }) |case| try testing.expectApproxEqAbs(case[1] * 3600, chicago.offsetAt(case[0]), 1e-6);
    // In the south, summer spans the new year; also, half hours.
    const adelaide: Zone = .{ .named = (try zones.find(arena.allocator(), "Australia/Adelaide")).? };
    try testing.expectEqual(10.5 * 3600, adelaide.offsetAt(seconds(2090, 1, 1, 0, 0, 0)));
    try testing.expectEqual(9.5 * 3600, adelaide.offsetAt(seconds(2090, 7, 1, 0, 0, 0)));
    // Any date a caller may come up with.
    for ([_]f64{ 1e300, -1e300, std.math.inf(f64) }) |far| _ = chicago.offsetAt(far);
}

test "time zones: found by all their names" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const zones: Zones = try .builtIn(arena.allocator());
    const at: i64 = @intFromFloat(seconds(2026, 7, 1, 0, 0, 0));
    for ([_][]const u8{ "US/Central", "america/chicago", "CST6CDT" }) |name| try testing.expectEqual(-5 * 3600, (try zones.find(arena.allocator(), name)).?.offsetAt(at));
    for ([_][]const u8{ "", "US", "Central", "America/Chicago US/Central", "#" }) |name| try testing.expectEqual(null, try zones.find(arena.allocator(), name));
    try zones.check();
    const names = try zones.list(arena.allocator());
    try testing.expect(names.len > 500);
    // Each can be read.
    for (names) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const zone = try zones.find(arena.allocator(), name) orelse return error.TestUnexpectedResult;
        try testing.expect(@abs(zone.offsetAt(at)) <= 14 * 3600);
    }
}

test "time zones: a file as people write it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text =
        \\# version 2030a
        \\# Rule NAME FROM TO - IN ON AT SAVE LETTER/S
        \\Rule\tTown\t2000\tonly\t-\tMar\tlastSun\t2:00s\t1:00\tS
        \\Rule\tTown\t2000\tmax\t-\tOct\tSun<=25\t1:00u\t0\t- # a remark
        \\Rule\tTown\t2001\tmaximum\t-\tApril\tSun>=1\t2:00\t1:00\tS
        \\Zone\tHere/Town\t0:59:58 -\tLMT\t1900
        \\\t\t\t1:00\tTown\tT%sT
        \\Link\tHere/Town\tTown
    ;
    const tabbed = try std.mem.replaceOwned(u8, arena.allocator(), text, "\\t", "\t");
    const zones: Zones = try .parse(arena.allocator(), tabbed);
    try zones.check();
    try testing.expectEqualStrings("2030a", zones.version);
    const town = (try zones.find(arena.allocator(), "town")).?;
    for ([_]struct { f64, i64 }{
        .{ seconds(1800, 1, 1, 0, 0, 0), 3598 },
        .{ seconds(1950, 1, 1, 0, 0, 0), 3600 },
        .{ seconds(2000, 3, 26, 0, 59, 59), 3600 },
        .{ seconds(2000, 3, 26, 1, 0, 0), 7200 },
        .{ seconds(2000, 10, 22, 0, 59, 59), 7200 },
        .{ seconds(2000, 10, 22, 1, 0, 0), 3600 },
        .{ seconds(2001, 4, 1, 1, 0, 0), 7200 },
        .{ seconds(2401, 4, 1, 1, 0, 0), 7200 },
        .{ seconds(4801, 4, 1, 0, 59, 59), 3600 },
        .{ seconds(4801, 4, 1, 1, 0, 0), 7200 },
    }) |case| try testing.expectEqual(case[1], town.offsetAt(@intFromFloat(case[0])));
}

test "time zones: a file that is none, or not whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        "",
        "<html>404</html>",
        "# version 2030a\n",
        "Z A 0 - GMT",
        "# version 2030a\nZ A 0 - LMT 1900",
        "# version 2030a\nZ A 0 - LMT 99999",
        "# version 2030a\nZ A 0:0:0:0 - LMT",
        "# version 2030a\nZ A 999 - LMT",
        "# version 2030a\nR a 1900 o - J 1 0 0 -\nZ A 0 a LMT",
        "# version 2030a\nR a 1900 o - Ja Su>1 0 0 -\nZ A 0 a LMT",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expectError(error.Malformed, Zones.parse(arena.allocator(), text));
    }
    for ([_][]const u8{ "# version 2030a\nZ A 0 a LMT", "# version 2030a\nZ A 0 - LMT\nL B C" }) |text| {
        try testing.expectError(error.Malformed, (try Zones.parse(arena.allocator(), text)).check());
    }
}

test "time zones: the kept file counts if it is newer" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try arena.allocator().print(".zig-cache/tmp/{s}/tzdata.zi", .{&tmp.sub_path});
    try testing.expectEqual(.built_in, (try Zones.load(arena.allocator(), testing.io, file)).origin);
    for ([_]struct { []const u8, @FieldType(Zones, "origin") }{ .{ "# version 9999a\nZ A 0 - GMT", .kept }, .{ "# version 2000a\nZ A 0 - GMT", .built_in }, .{ "# version 9999a\nZ A", .built_in } }) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "tzdata.zi", .data = case[0] });
        try testing.expectEqual(case[1], (try Zones.load(arena.allocator(), testing.io, file)).origin);
    }
    try testing.expect(Zones.isNewer("2027a", "2026f") and !Zones.isNewer("2026f", "2026f"));
}
