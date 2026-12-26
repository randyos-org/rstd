//! Tests: architectures' register names to codes and back, and register
//! blocks read and written through their ranges.

const std = @import("std");
const sysinfo = @import("builtin");
const arch = @import("../__root__.zig");

const testing = std.testing;
const x64 = arch.x64;

test "arch: every x64 register's name gives its code back" {
    const info = arch.infoFromArch(.x64);
    try testing.expectEqual(x64.reg_code_count, info.regCodeCount());
    for (info.names, 0..) |name, code| {
        try testing.expectEqual(@as(arch.RegCode, @intCast(code)), arch.regCodeFromName(info, name));
    }
    try testing.expectEqual(@backingInt(x64.RegCode.rip), arch.regCodeFromName(info, "rip"));
    try testing.expectEqual(@backingInt(x64.RegCode.xmm7), arch.regCodeFromName(info, "xmm7"));
    try testing.expectEqual(0, arch.regCodeFromName(info, "rzz"));
    try testing.expectEqual(0, arch.regCodeFromName(info, ""));
}

test "arch: the instruction and stack pointers are read and written in the block" {
    const info = arch.infoFromArch(.x64);
    var block: x64.RegBlock = .{};
    try testing.expect(arch.writeIp(info, block.bytes(), 0x1_4000_1000));
    try testing.expect(arch.writeSp(info, block.bytes(), 0x7ff0));
    try testing.expectEqual(0x1_4000_1000, arch.ipFromBlock(info, block.constBytes()));
    try testing.expectEqual(0x7ff0, arch.spFromBlock(info, block.constBytes()));
    if (sysinfo.target.cpu.arch.endian() == .little) {
        try testing.expectEqual(0x1_4000_1000, block.rip);
        try testing.expectEqual(0x7ff0, block.rsp);
    }
    try testing.expectEqual(0xcc, info.trap[0]);
}

test "arch: a range is cut to the block, and one outside it reads nothing" {
    const info = arch.infoFromArch(.x64);
    var block: x64.RegBlock = .{};
    const bytes = block.bytes();
    bytes[bytes.len - 1] = 0xab;
    var dst: [4]u8 = @splat(0);
    const last: u16 = @intCast(bytes.len - 1);
    try testing.expect(arch.readRange(info, bytes, .{ .min = last, .max = last + 4 }, &dst));
    try testing.expectEqual(0xab, dst[0]);
    try testing.expect(!arch.readRange(info, bytes, .{ .min = last + 1, .max = last + 9 }, &dst));
    try testing.expect(!arch.writeRange(info, bytes, .{ .min = 8, .max = 8 }, &dst));
    try testing.expect(arch.writeRange(info, bytes, x64.reg_ranges[@backingInt(x64.RegCode.ah)], &.{0x5a}));
    try testing.expectEqual(0x5a, bytes[1]);
}

test "arch: an architecture without registers reads zeros and writes nothing" {
    const info = arch.infoFromArch(.arm64);
    var block: [16]u8 = @splat(0xff);
    try testing.expectEqual(0, info.reg_block_size);
    try testing.expectEqual(0, arch.ipFromBlock(info, &block));
    try testing.expect(!arch.writeIp(info, &block, 1));
    try testing.expectEqual(0, arch.regCodeFromName(info, "rip"));
}

test "arch: address sizes" {
    try testing.expectEqual(8, arch.Arch.x64.byteSize());
    try testing.expectEqual(4, arch.Arch.arm32.byteSize());
    try testing.expectEqual(0, arch.Arch.null.bitSize());
    try testing.expectEqual(.x64, arch.Arch.fromCoffMachine(.AMD64));
    try testing.expectEqual(.arm64, arch.Arch.fromCoffMachine(.ARM64));
    try testing.expectEqual(.null, arch.Arch.fromCoffMachine(.RISCV64));
}

test "arch: RDI's register codes give the x64 codes of the same names" {
    const rdi_regs = @import("../../rdi/regs.zig");
    const info = arch.infoFromArch(.x64);
    for (arch.rdi_reg_code_from_x64, 0..) |rdi_code, code| {
        if (rdi_code != .nil) try testing.expectEqualStrings(info.names[code], rdi_code.name());
    }
    try testing.expectEqual(@backingInt(x64.RegCode.rax), arch.regCodeFromRdi(.x64, @backingInt(rdi_regs.RegCodeX64.rax)));
    try testing.expectEqual(@backingInt(x64.RegCode.rsp), arch.regCodeFromRdi(.x64, @backingInt(rdi_regs.RegCodeX64.rsp)));
    try testing.expectEqual(@backingInt(x64.RegCode.ss), arch.regCodeFromRdi(.x64, @backingInt(rdi_regs.RegCodeX64.ss)));
    try testing.expectEqual(@backingInt(x64.RegCode.zmm31), arch.regCodeFromRdi(.x64, @backingInt(rdi_regs.RegCodeX64.zmm31)));
    try testing.expectEqual(@backingInt(x64.RegCode.cetssp), arch.regCodeFromRdi(.x64, @backingInt(rdi_regs.RegCodeX64.cetssp)));
    // no code for one RDI does not have, nor on an architecture without a table
    try testing.expectEqual(0, arch.regCodeFromRdi(.x64, 200));
    try testing.expectEqual(0, arch.regCodeFromRdi(.arm64, @backingInt(rdi_regs.RegCodeX64.rax)));
    try testing.expectEqual(arch.Arch.x64, arch.fromRdiArch(.x64));
    try testing.expectEqual(arch.Arch.null, arch.fromRdiArch(.null));
}
