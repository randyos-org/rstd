//! Tests: the x64 register block's layout, the register table's ranges, the
//! debug registers and the XSAVE helpers.

const std = @import("std");
const sysinfo = @import("builtin");
const x64 = @import("../__root__.zig");

const testing = std.testing;
const RegCode = x64.RegCode;

fn range(code: RegCode) [2]u16 {
    const r = x64.reg_ranges[@backingInt(code)];
    return .{ r.min, r.max };
}

test "x64: the register block is laid out as the reference's X64_RegBlock" {
    try testing.expectEqual(2488, @sizeOf(x64.RegBlock));
    try testing.expectEqual(144, @offsetOf(x64.RegBlock, "rip"));
    try testing.expectEqual(224, @offsetOf(x64.RegBlock, "st"));
    try testing.expectEqual(310, @offsetOf(x64.RegBlock, "fop"));
    try testing.expectEqual(320, @offsetOf(x64.RegBlock, "fip"));
    try testing.expectEqual(344, @offsetOf(x64.RegBlock, "ss"));
    try testing.expectEqual(360, @offsetOf(x64.RegBlock, "zmm"));
    try testing.expectEqual(2408, @offsetOf(x64.RegBlock, "k"));
    try testing.expectEqual(2480, @offsetOf(x64.RegBlock, "cetssp"));
    try testing.expectEqual(189, x64.reg_code_count);
}

test "x64: registers and their aliases cover the right bytes" {
    try testing.expectEqual([2]u16{ 0, 0 }, range(.nil));
    try testing.expectEqual([2]u16{ 0, 8 }, range(.rax));
    try testing.expectEqual([2]u16{ 0, 4 }, range(.eax));
    try testing.expectEqual([2]u16{ 0, 2 }, range(.ax));
    try testing.expectEqual([2]u16{ 0, 1 }, range(.al));
    try testing.expectEqual([2]u16{ 1, 2 }, range(.ah));
    try testing.expectEqual([2]u16{ 120, 128 }, range(.r15));
    try testing.expectEqual([2]u16{ 120, 121 }, range(.r15b));
    try testing.expectEqual([2]u16{ 144, 146 }, range(.ip));
    try testing.expectEqual([2]u16{ 234, 244 }, range(.st1));
    try testing.expectEqual([2]u16{ 234, 242 }, range(.mm1));
    try testing.expectEqual([2]u16{ 360 + 3 * 64, 360 + 3 * 64 + 16 }, range(.xmm3));
    try testing.expectEqual([2]u16{ 360 + 15 * 64, 360 + 15 * 64 + 32 }, range(.ymm15));
    try testing.expectEqual([2]u16{ 360 + 31 * 64, 360 + 32 * 64 }, range(.zmm31));
    try testing.expectEqual([2]u16{ 2408 + 7 * 8, 2408 + 8 * 8 }, range(.k7));
    try testing.expect(x64.reg_is_vector[@backingInt(RegCode.xmm0)]);
    try testing.expect(!x64.reg_is_vector[@backingInt(RegCode.rip)]);
    try testing.expectEqual(@backingInt(RegCode.rbx), x64.reg_bases[@backingInt(RegCode.bh)]);
    try testing.expectEqual(0, x64.reg_bases[@backingInt(RegCode.rbx)]);
}

test "x64: every alias lies inside its base register" {
    for (x64.reg_table, 0..) |row, i| {
        const r = x64.reg_ranges[i];
        try testing.expect(r.max >= r.min and r.max <= @sizeOf(x64.RegBlock));
        if (row.base == .nil) continue;
        const b = x64.reg_ranges[@backingInt(row.base)];
        try testing.expect(r.min >= b.min and r.max <= b.max);
        try testing.expectEqual(.nil, x64.reg_table[@backingInt(row.base)].base);
    }
}

test "x64: a hardware breakpoint sets its address and DR7's bits" {
    var drs: [8]u64 = @splat(0);
    try x64.setDebugBreak(&drs, 1, 0x1000, 4, .local, .write);
    try testing.expectEqual(0x1000, drs[1]);
    try testing.expectEqual(@as(u64, 1) << 2, drs[7] & 0xff);
    try testing.expectEqual(0b1101, (drs[7] >> 20) & 0xf);
    try x64.setDebugBreak(&drs, 3, 0x2000, 8, .global, .read_write_no_fetch);
    try testing.expectEqual(@as(u64, 2) << 6, drs[7] & (3 << 6));
    try testing.expectEqual(0b1011, (drs[7] >> 28) & 0xf);
    try x64.setDebugBreak(&drs, 1, 0, 0, .null, .null);
    try testing.expectEqual(0, (drs[7] >> 2) & 3);
    try testing.expectEqual(0, (drs[7] >> 20) & 0xf);
    try testing.expectError(error.ExecuteWithSize, x64.setDebugBreak(&drs, 0, 0x10, 1, .local, .exec));
    try testing.expectError(error.BadSize, x64.setDebugBreak(&drs, 0, 0x10, 3, .local, .write));
}

test "x64: the abridged x87 tag word marks the registers that are not empty" {
    try testing.expectEqual(0, x64.xsaveTagWordFromRealTagWord(0xffff));
    try testing.expectEqual(0xff, x64.xsaveTagWordFromRealTagWord(0));
    try testing.expectEqual(0b1000_0001, x64.xsaveTagWordFromRealTagWord(0x3ffc));
}

test "x64: XSAVE's legacy components sit where the architecture puts them" {
    const both = x64.XStateComponent.fp.flag() | x64.XStateComponent.sse.flag();
    try testing.expectEqual(0, x64.xsaveOffset(0, .sse));
    const want: u32 = if (sysinfo.target.cpu.arch == .x86_64) 160 else 0;
    try testing.expectEqual(want, x64.xsaveOffset(both, .sse));
    try testing.expectEqual(0, x64.xsaveOffset(both, .fp));
}

test "x64: the vector registers' upper halves are read from the state behind a CONTEXT" {
    const wc = x64.wincontext;
    const area = 24;
    for ([_]bool{ false, true }) |compact| {
        var context: [wc.size + area + 64 + 256 + 64 + 512]u8 = @splat(0);
        const ex = context[wc.size..];
        std.mem.writeInt(i32, ex[16..20], area, .little);
        std.mem.writeInt(u32, ex[20..24], context.len - wc.size - area, .little);
        const x = ex[area..];
        // AVX and the upper halves of zmm; k0 to k7 as they were at first
        std.mem.writeInt(u64, x[0..8], 1 << 2 | 1 << 6, .little);
        if (compact) std.mem.writeInt(u64, x[8..16], 1 << 63 | 1 << 2 | 1 << 5 | 1 << 6 | 1 << 7, .little);
        x[64 + 16] = 0xa1; // ymm1
        x[64 + 256 + 64 + 32] = 0xb1; // zmm1, right behind in both
        var regs: x64.RegBlock = .{};
        regs.k[0] = 5;
        regs.zmm[16].u8[0] = 5;
        try testing.expect(wc.readExtended(&regs, &context, .{ .opmask = 832, .zmm_h = 896, .zmm = 1408 }));
        try testing.expectEqual(0xa1, regs.zmm[1].u8[16]);
        try testing.expectEqual(0xb1, regs.zmm[1].u8[32]);
        try testing.expectEqual(0, regs.k[0]);
        try testing.expectEqual(0, regs.zmm[16].u8[0]);
        try testing.expect(!wc.readExtended(&regs, context[0..wc.size], .{}));
        try testing.expect(!wc.readExtended(&regs, context[0 .. wc.size + area + 32], .{}));
    }
}

test "x64: a CONTEXT written is read back the same" {
    const wc = x64.wincontext;
    // zeroed, as the bytes between the fields are compared too
    var regs = std.mem.zeroes(x64.RegBlock);
    regs.rax = 1;
    regs.r15 = 15;
    regs.rip = 0x1234;
    regs.rflags = 0x246;
    regs.cs = 0x33;
    regs.dr7 = 0x401;
    regs.fcw = 0x27f;
    regs.ftw = 0x80;
    regs.mxcsr = 0x1f80;
    @memset(std.mem.asBytes(&regs.st[7]), 0x3e);
    regs.zmm[3].u8[0] = 1;
    regs.zmm[3].u8[20] = 2;
    regs.zmm[3].u8[40] = 3;
    regs.zmm[31].u8[63] = 4;
    regs.k[7] = 5;
    var context: [wc.extended_size]u8 = undefined;
    wc.write(&context, &regs);
    var got = std.mem.zeroes(x64.RegBlock);
    try testing.expect(wc.read(&got, &context) and wc.readExtended(&got, &context, .{}));
    try testing.expectEqualSlices(u8, std.mem.asBytes(&regs), std.mem.asBytes(&got));
}
