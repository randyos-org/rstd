//! Calls into the copies `rstdbuild.cpu.addMultiversion` made of
//! `_test/kernels` (`build/__root__.zig`): every copy this CPU runs, the
//! others skipped and said so.

const std = @import("std");
const rstd = @import("rstd");
const cpu = rstd.cpu;
const kernels = @import("rstd_cpu_test_kernels");

fn numbers() [1001]u32 {
    var xs: [1001]u32 = undefined;
    for (&xs, 0..) |*x, i| x.* = @intCast(i * 7919 % 100_003);
    return xs;
}

test "each copy is built for its level and gives the floor's answers" {
    const xs = numbers();
    const want = kernels.copies[0].sum(&xs);
    inline for (kernels.levels, 0..) |copy_level, i| {
        const level: cpu.Level = copy_level;
        if (cpu.callAt(kernels, level, "builtLevel", .{})) |built| {
            // the floor is the target's own CPU, which may have more
            if (comptime cpu.Level == cpu.levels.X86) {
                if (i == 0) try std.testing.expect(built >= @backingInt(level) + 1) else try std.testing.expectEqual(@backingInt(level) + 1, built);
            }
            try std.testing.expectEqual(@as(?u64, want), cpu.callAt(kernels, level, "sum", .{&xs}));
        } else cpu.reportSkip(level);
    }
}

test "call runs the copy chosen, and a cap moves it" {
    const xs = numbers();
    try std.testing.expectEqual(cpu.callAt(kernels, cpu.chosen(kernels), "builtLevel", .{}), cpu.call(kernels, "builtLevel", .{}));
    try std.testing.expectEqual(kernels.copies[0].sum(&xs), cpu.call(kernels, "sum", .{&xs}));
    if (comptime !cpu.dispatching) return;
    const before = cpu.cap();
    defer cpu.forceLevel(before);
    cpu.forceLevel(.v1);
    try std.testing.expectEqual(@as(cpu.Level, kernels.levels[0]), cpu.chosen(kernels));
    try std.testing.expectEqual(kernels.copies[0].lanes(), cpu.call(kernels, "lanes", .{}));
}

test "errors and generic functions pass through" {
    const xs = [_]u32{ 1, 2, 3 };
    try std.testing.expectError(error.NotFound, cpu.call(kernels, "firstOver", .{ &xs, 5 }));
    try std.testing.expectEqual(@as(usize, 1), try cpu.call(kernels, "firstOver", .{ &xs, 1 }));
    try std.testing.expectEqual(@as(u32, 12), cpu.call(kernels, "scaled", .{ u32, 3, 4 }));
}
