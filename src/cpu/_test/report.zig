//! The dispatch report: one line per fact, the copy `call` runs named.

const std = @import("std");
const rstd = @import("rstd");
const cpu = rstd.cpu;
const kernels = @import("rstd_cpu_test_kernels");

test "writeLevels names the level, the detected one, the cap and the floor" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try cpu.writeLevels(&out.writer);
    const text = out.written();
    var buf: [32]u8 = undefined;
    try std.testing.expect(std.mem.find(u8, text, try std.fmt.bufPrint(&buf, "level: {t}\n", .{cpu.level()})) != null);
    try std.testing.expect(std.mem.find(u8, text, try std.fmt.bufPrint(&buf, "floor: {t}\n", .{cpu.floor})) != null);
    try std.testing.expect(std.mem.find(u8, text, "cap: ") != null);
    try std.testing.expectEqual(@as(usize, 5), std.mem.countScalar(u8, text, '\n'));
}

test "writeCopies names the copy call runs, then every copy" {
    if (comptime !cpu.dispatching) return error.SkipZigTest;
    const before = cpu.cap();
    defer cpu.forceLevel(before);
    cpu.forceLevel(.v1);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try cpu.writeCopies(&out.writer, "sums", kernels);
    var want: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer want.deinit();
    try want.writer.print("sums: {t} (copies:", .{cpu.floor});
    inline for (kernels.levels) |l| {
        const level: cpu.Level = l;
        try want.writer.print(" {t}", .{level});
    }
    try want.writer.writeAll(")\n");
    try std.testing.expectEqualStrings(want.written(), out.written());
}
