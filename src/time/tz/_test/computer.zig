//! Tests of `../computer.zig`.

const std = @import("std");
const rstd = @import("rstd");
const tz = rstd.time.tz;

test "time zones: the zone of this computer" {
    try std.testing.expectEqualStrings("America/Chicago", tz.computer.nameOfLink("/usr/share/zoneinfo/America/Chicago").?);
    try std.testing.expectEqualStrings("Europe/Paris", tz.computer.nameOfLink("/var/db/timezone/zoneinfo/Europe/Paris").?);
    try std.testing.expectEqual(null, tz.computer.nameOfLink("/etc/zoneinfo/"));
    try std.testing.expectEqual(null, tz.computer.nameOfLink("UTC"));
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const zones: tz.Zones = try .builtIn(arena.allocator());
    const zone: tz.Zone = try .ofComputer(&zones, arena.allocator(), std.testing.io);
    try std.testing.expect(@abs(zone.offsetAt(@as(f64, 1.8e9))) <= 14 * std.time.s_per_hour);
}
