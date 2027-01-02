//! `call`, `callAt` and `chosen` over a module made by hand in the shape
//! `rstdbuild.cpu.addMultiversion` generates: copies, lowest level first.

const std = @import("std");
const rstd = @import("rstd");
const cpu = rstd.cpu;

fn Copy(comptime id: u8) type {
    return struct {
        pub fn which() u8 {
            return id;
        }
        pub fn add(a: u32, b: u32) u32 {
            return a + b;
        }
    };
}

const x86 = cpu.Level == cpu.levels.X86;

/// Copies for v1, v3 and v4 on x86-64; one elsewhere.
const fake = if (x86) struct {
    pub const copies = .{ Copy(0), Copy(1), Copy(2) };
    pub const levels = .{ .v1, .v3, .v4 };
} else struct {
    pub const copies = .{Copy(0)};
    pub const levels = .{.baseline};
};

/// The fake copy at or below `l`: the highest.
fn copyFor(l: cpu.levels.X86) u8 {
    return switch (l) {
        .v1, .v2 => 0,
        .v3 => 1,
        .v4 => 2,
    };
}

/// The level a cap of `c` gives: the detected level at most, the floor at least.
fn capped(c: cpu.levels.X86) cpu.levels.X86 {
    const d = cpu.detected();
    const l = if (@backingInt(c) < @backingInt(d)) c else d;
    return if (@backingInt(l) < @backingInt(cpu.floor)) cpu.floor else l;
}

test "call runs the copy chosen" {
    const which = cpu.call(fake, "which", .{});
    try std.testing.expectEqual(@as(?u8, which), cpu.callAt(fake, cpu.chosen(fake), "which", .{}));
    try std.testing.expectEqual(@as(u32, 5), cpu.call(fake, "add", .{ 2, 3 }));
    if (comptime !x86 or !cpu.dispatching) return;
    try std.testing.expectEqual(copyFor(cpu.level()), which);
}

test "a cap moves the copy, and callAt skips what the CPU cannot run" {
    if (comptime !x86 or !cpu.dispatching) return error.SkipZigTest;
    const before = cpu.cap();
    defer cpu.forceLevel(before);
    for ([_]cpu.levels.X86{ .v1, .v2, .v3, .v4 }) |c| {
        cpu.forceLevel(c);
        try std.testing.expectEqual(capped(c), cpu.level());
        try std.testing.expectEqual(copyFor(capped(c)), cpu.call(fake, "which", .{}));
    }
    // callAt does not take the floor into account: it runs the copy that serves the level asked
    try std.testing.expectEqual(@as(?u8, 0), cpu.callAt(fake, .v2, "which", .{}));
    if (!cpu.runnable(.v4)) try std.testing.expectEqual(@as(?u8, null), cpu.callAt(fake, .v4, "which", .{}));
}
