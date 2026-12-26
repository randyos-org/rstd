//! Tests: x86's registers, by name and in the x64 block, and its Windows
//! `CONTEXT` read and written.

const std = @import("std");
const arch = @import("../../__root__.zig");

const testing = std.testing;
const x64 = arch.x64;
const wincontext = arch.x86.wincontext;

fn range(name: []const u8) arch.Range {
    const info = arch.infoFromArch(.x86);
    return info.ranges[arch.regCodeFromName(info, name)];
}

fn base(name: []const u8) []const u8 {
    const info = arch.infoFromArch(.x86);
    return info.names[info.bases[arch.regCodeFromName(info, name)]];
}

test "arch: x86's registers have their names, sizes and wholes, and x64's own none" {
    const info = arch.infoFromArch(.x86);
    for ([_][]const u8{ "eax", "esp", "eip", "eflags", "dr7" }) |n| try testing.expectEqual(4, range(n).len());
    for ([_][]const u8{ "ax", "ip", "cs", "ah", "xmm7", "ymm0", "mm7", "st0" }) |n| try testing.expect(range(n).len() != 0);
    for ([_][]const u8{ "rax", "rip", "r8", "r15b", "sil", "xmm8", "zmm31", "gsbase", "cetssp" }) |n| try testing.expectEqual(0, arch.regCodeFromName(info, n));
    try testing.expectEqualStrings("eax", base("ah"));
    try testing.expectEqualStrings("eip", base("ip"));
    try testing.expectEqualStrings("zmm3", base("xmm3"));
    try testing.expectEqualStrings("", base("ebx"));
    const regs = @import("../../../rdi/regs.zig").RegCodeX64;
    try testing.expectEqual(arch.regCodeFromName(info, "ebp"), arch.regCodeFromRdi(.x86, @backingInt(regs.rbp)));
    try testing.expectEqual(info.ip_code, arch.regCodeFromRdi(.x86, @backingInt(regs.rip)));
}

test "arch: an x86 CONTEXT written and read again" {
    var want: x64.RegBlock = .{};
    const values = .{ .rax = 0x1111_2222, .rsp = 0x19_ff00, .rbp = 0x19_ff20, .rip = 0x40_1000, .rflags = 0x246, .cs = 0x23, .fs = 0x53, .dr7 = 0x401, .fcw = 0x27f, .fip = 0x40_1003, .fcs = 0x23, .fdp = 0x19_0000, .fds = 0x2b, .mxcsr = 0x1f80, .mxcsr_mask = 0xffff };
    inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |n| @field(want, n) = @field(values, n);
    want.zmm[7].u8[0..16].* = @splat(0xab);
    want.st[2] = .{ .int1_frac63 = 5, .sign1_exp15 = 6 };
    var ctx: [wincontext.size]u8 = @splat(0);
    try testing.expect(wincontext.write(&ctx, &want));
    // the mask is the processor's, never written
    std.mem.writeInt(u32, ctx[wincontext.fxsave_offset + 28 ..][0..4], want.mxcsr_mask, .little);
    var got: x64.RegBlock = .{};
    try testing.expect(wincontext.read(&got, &ctx));
    try testing.expectEqualSlices(u8, want.constBytes(), got.constBytes());
    try testing.expect(!wincontext.read(&got, ctx[0 .. ctx.len - 1]));
}
