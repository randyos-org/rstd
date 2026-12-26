const std = @import("std");
const target = @import("../target.zig");
const x64 = @import("../x64.zig");
const RegBlock = @import("../../arch/x64/__root__.zig").RegBlock;

const testing = std.testing;

fn reg(name: []const u8, bits: u32) target.Register {
    return .{ .name = name, .bits = bits, .number = 0 };
}

test "gdbremote x64: registers in a block" {
    var b: RegBlock = .{ .rflags = std.math.maxInt(u64) };
    x64.put(&b, reg("rip", 64), &.{ 0, 0x10, 0, 0x80, 0xff, 0xff, 0xff, 0xff });
    x64.put(&b, reg("eflags", 32), &.{ 0x46, 2, 0, 0 });
    x64.put(&b, reg("cs", 32), &.{ 8, 0, 0, 0 });
    x64.put(&b, reg("ftag", 32), &.{ 0xfc, 0xff, 0, 0 });
    x64.put(&b, reg("xmm17", 128), &@as([16]u8, @splat(0x11)));
    x64.put(&b, reg("ymm17h", 128), &@as([16]u8, @splat(0x22)));
    x64.put(&b, reg("cr3", 64), &@as([8]u8, @splat(0xff)));
    x64.put(&b, reg("xmm32", 128), &@as([16]u8, @splat(0xff)));
    try testing.expectEqual(0xffffffff80001000, b.rip);
    try testing.expectEqual(0x246, b.rflags);
    try testing.expectEqual(8, b.cs);
    try testing.expectEqual(1, b.ftw);
    try testing.expectEqualSlices(u64, &.{ 0x1111111111111111, 0x1111111111111111, 0x2222222222222222, 0x2222222222222222, 0, 0, 0, 0 }, &b.zmm[17].u64);
}

test "gdbremote x64: a block written over what the target has" {
    var regs = [_]target.Register{ reg("rax", 64), reg("cr3", 64), reg("cs", 32), reg("ftag", 32) };
    var off: u32 = 0;
    for (&regs) |*r| {
        r.offset = off;
        off += r.size();
    }
    const d: target.Description = .{ .registers = &regs, .size = off };
    var all: [24]u8 = @splat(0xaa);
    x64.write(&all, d, &.{ .rax = 0x0102, .cs = 0x33, .ftw = 0xff });
    try testing.expectEqualSlices(u8, &.{ 2, 1, 0, 0, 0, 0, 0, 0 }, all[0..8]);
    try testing.expectEqualSlices(u8, &@as([8]u8, @splat(0xaa)), all[8..16]);
    try testing.expectEqualSlices(u8, &.{ 0x33, 0, 0xaa, 0xaa }, all[16..20]);
    // all eight hold something as they are: their tags stay
    try testing.expectEqualSlices(u8, &.{ 0xaa, 0xaa }, all[20..22]);
    try testing.expect(!x64.describes(d));
}
