//! Tests of `../zone.zig`.

const std = @import("std");
const rstd = @import("rstd");
const tz = rstd.time.tz;
const Zone = tz.Zone;
const seconds = @import("unix.zig").seconds;

const testing = std.testing;

fn newYork(arena: std.mem.Allocator, zones: *const tz.Zones) !Zone {
    return .{ .named = (try zones.find(arena, "America/New_York")).? };
}

test "time zones: the next midnight, on the days when clocks change too" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const zones: tz.Zones = try .builtIn(arena.allocator());
    const zone = try newYork(arena.allocator(), &zones);
    // Days of 23 and 25 hours, and a normal one.
    for ([_]struct { [2]f64, f64 }{ .{ .{ 3, 8 }, 23 }, .{ .{ 11, 1 }, 25 }, .{ .{ 7, 4 }, 24 } }) |case| {
        const day, const hours = case;
        const begins = zone.toUniversal(seconds(2026, day[0], day[1], 0, 0, 0));
        try testing.expectEqual(begins + hours * 3600, zone.midnightAfter(begins));
        try testing.expectEqual(begins, zone.midnightAfter(begins - 1));
    }
}

test "time zones: the hour that comes twice, and the one skipped" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const zones: tz.Zones = try .builtIn(arena.allocator());
    const zone = try newYork(arena.allocator(), &zones);
    // 1:30 on 2026 November 1 comes at 5:30 and at 6:30 Universal Time
    const local = seconds(2026, 11, 1, 1, 30, 0);
    try testing.expectError(error.Ambiguous, zone.universalOf(local, null));
    try testing.expectEqual(seconds(2026, 11, 1, 5, 30, 0), try zone.universalOf(local, 0));
    try testing.expectEqual(seconds(2026, 11, 1, 6, 30, 0), try zone.universalOf(local, 1));
    try testing.expectEqual(.{ local, @as(u1, 0) }, zone.localOf(seconds(2026, 11, 1, 5, 30, 0)));
    try testing.expectEqual(.{ local, @as(u1, 1) }, zone.localOf(seconds(2026, 11, 1, 6, 30, 0)));
    // 2:30 on 2026 March 8 is never shown: it counts on from before, 7:30
    try testing.expectEqual(seconds(2026, 3, 8, 7, 30, 0), try zone.universalOf(seconds(2026, 3, 8, 2, 30, 0), null));
    // an ordinary time needs no fold
    try testing.expectEqual(seconds(2026, 7, 4, 16, 0, 0), try zone.universalOf(seconds(2026, 7, 4, 12, 0, 0), null));
}

test "time zones: a vector of times" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const zones: tz.Zones = try .builtIn(arena.allocator());
    const zone = try newYork(arena.allocator(), &zones);
    const V = @Vector(4, f64);
    const utc: V = .{ seconds(2026, 7, 4, 16, 0, 0), seconds(2026, 1, 1, 12, 0, 0), seconds(2026, 11, 1, 5, 30, 0), seconds(2026, 11, 1, 6, 30, 0) };
    const offsets = zone.offsetAt(utc);
    const local, const fold = zone.localOf(utc);
    inline for (0..4) |i| {
        try testing.expectEqual(zone.offsetAt(utc[i]), offsets[i]);
        try testing.expectEqual(zone.localOf(utc[i]), .{ local[i], fold[i] });
    }
    try testing.expectEqual(@Vector(4, u1){ 0, 0, 0, 1 }, fold);
    try testing.expectEqual(utc, try zone.universalOf(local, fold));
    try testing.expectError(error.Ambiguous, zone.universalOf(local, null));
    const fixed: Zone = .{ .fixed = -3600 };
    try testing.expectEqual(utc - @as(V, @splat(3600)), fixed.offsetAt(utc) + utc);
}
