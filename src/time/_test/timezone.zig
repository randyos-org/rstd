//! Tests of `../timezone.zig`.

const std = @import("std");
const rstd = @import("rstd");
const time = rstd.time;

const sec = time.ymdhmsToJ2ks;

fn usZones(arena: std.mem.Allocator) !time.UsZones {
    const zones = try arena.create(time.tz.Zones);
    zones.* = try .builtIn(arena);
    return .init(arena, zones);
}

test "time: UTC to US local time and back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const us = try usZones(arena.allocator());
    try std.testing.expectEqual(sec(2024, 7, 1, 8, 0, 0), try time.utcJ2ksToEasternJ2ks(sec(2024, 7, 1, 12, 0, 0)));
    try std.testing.expectEqual(sec(2024, 1, 1, 6, 0, 0), try time.utcJ2ksToCentralJ2ks(sec(2024, 1, 1, 12, 0, 0)));
    try std.testing.expectEqual(sec(2024, 7, 1, 6, 0, 0), try time.utcJ2ksToMountainJ2ks(sec(2024, 7, 1, 12, 0, 0)));
    try std.testing.expectEqual(sec(2024, 7, 1, 12, 0, 0), try time.pacificJ2ksToUtcJ2ks(sec(2024, 7, 1, 5, 0, 0), null));
    try std.testing.expectEqualStrings("CDT", try us.central.tzName(sec(2024, 7, 1, 12, 0, 0), true, null));
    try std.testing.expectEqualStrings("CST", try us.central.tzName(sec(2024, 1, 1, 12, 0, 0), false, null));
    try std.testing.expectEqual(sec(2024, 7, 1, 7, 0, 0), try time.unixToCentralJ2ks(time.utcJ2ksToUnix(sec(2024, 7, 1, 12, 0, 0))));
    // before 2007, DST began on the first Sunday of April
    try std.testing.expectEqual(0.0, try us.eastern.isDst(sec(2006, 3, 20, 12, 0, 0), true, null));
    try std.testing.expectEqual(1.0, try us.eastern.isDst(sec(2006, 4, 3, 12, 0, 0), true, null));
}

test "time: the repeated hour at the end of DST" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const us = try usZones(arena.allocator());
    const local = sec(2024, 11, 3, 1, 30, 0);
    try std.testing.expectError(error.AmbiguousDst, time.easternJ2ksToUtcJ2ks(local, null));
    try std.testing.expectEqual(sec(2024, 11, 3, 5, 30, 0), try time.easternJ2ksToUtcJ2ks(local, 0));
    try std.testing.expectEqual(sec(2024, 11, 3, 6, 30, 0), try time.easternJ2ksToUtcJ2ks(local, 1));
    // both passes map back, with their folds
    try std.testing.expectEqual(.{ local, @as(u1, 0) }, us.eastern.fromUtcJ2ks(sec(2024, 11, 3, 5, 30, 0)));
    try std.testing.expectEqual(.{ local, @as(u1, 1) }, us.eastern.fromUtcJ2ks(sec(2024, 11, 3, 6, 30, 0)));
    try std.testing.expectEqual(local, try time.utcJ2ksToEasternJ2ks(sec(2024, 11, 3, 5, 30, 0)));
}

test "time: US local times of a vector of times" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const us = try usZones(arena.allocator());
    const V = @Vector(4, f64);
    const F = @Vector(4, u1);
    // summer, winter, and both passes of the repeated hour
    const utc: V = .{ sec(2024, 7, 1, 12, 0, 0), sec(2024, 1, 1, 12, 0, 0), sec(2024, 11, 3, 5, 30, 0), sec(2024, 11, 3, 6, 30, 0) };
    const local, const fold = us.eastern.fromUtcJ2ks(utc);
    inline for (0..4) |i| try std.testing.expectEqual(us.eastern.fromUtcJ2ks(utc[i]), .{ local[i], fold[i] });
    try std.testing.expectEqual(F{ 0, 0, 0, 1 }, fold);
    try std.testing.expectEqual(utc, try time.easternJ2ksToUtcJ2ks(local, fold));
    try std.testing.expectError(error.AmbiguousDst, time.easternJ2ksToUtcJ2ks(local, null));
    try std.testing.expectEqual(V{ 1, 0, 1, 0 }, try us.eastern.isDst(utc, true, null));
    // no lane ambiguous: no fold needed
    const plain: V = .{ local[0], local[1], local[0], local[1] };
    try std.testing.expectEqual(V{ utc[0], utc[1], utc[0], utc[1] }, try time.easternJ2ksToUtcJ2ks(plain, null));
}

test "time: US zones from a given database" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const zones = try time.tz.Zones.builtIn(arena.allocator());
    try time.useZoneDatabase(&zones);
    try std.testing.expectEqual(sec(2024, 7, 1, 5, 0, 0), try time.utcJ2ksToPacificJ2ks(sec(2024, 7, 1, 12, 0, 0)));
}
