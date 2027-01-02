//! The level chosen: detected, capped, never below the floor.

const std = @import("std");
const rstd = @import("rstd");
const cpu = rstd.cpu;

fn atMost(a: cpu.Level, b: cpu.Level) bool {
    return @backingInt(a) <= @backingInt(b);
}

test "the level lies between the floor and the detected level" {
    try std.testing.expect(atMost(cpu.floor, cpu.level()));
    try std.testing.expect(atMost(cpu.level(), cpu.detected()));
    try std.testing.expect(cpu.runnable(cpu.floor));
    try std.testing.expect(cpu.runnable(cpu.detected()));
}

test "forceLevel caps the level, and a cap above the CPU's gives the CPU's" {
    if (comptime !cpu.dispatching) return error.SkipZigTest;
    const before = cpu.cap();
    defer cpu.forceLevel(before);
    cpu.forceLevel(.v1);
    try std.testing.expectEqual(cpu.floor, cpu.level());
    cpu.forceLevel(.v4);
    try std.testing.expectEqual(cpu.detected(), cpu.level());
    cpu.forceLevel(null);
    try std.testing.expectEqual(cpu.detected(), cpu.level());
    try std.testing.expectEqual(@as(?cpu.Level, null), cpu.cap());
}
