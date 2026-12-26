//! Frame data programs as compilers write them, read for what they say.

const std = @import("std");
const frame_data = @import("../frame_data.zig");
const frames = @import("../../unwind/x86_frames.zig");

const testing = std.testing;

const Saved = struct { frames.Reg, i32 };

fn expectSaved(rule: frames.Rule, want: []const Saved) !void {
    var bits: u8 = 0;
    for (want) |s| {
        const i = frames.keptIndex(s[0]) orelse return error.NotKept;
        bits |= @as(u8, 1) << @intCast(i);
        try testing.expectEqual(s[1], rule.at[i]);
    }
    try testing.expectEqual(bits, rule.saved);
    try testing.expectEqual(0, rule.by_register);
}

fn parse(program: []const u8) !frame_data.Frame {
    return frame_data.parse(program, .{ .local_size = 24, .saved_regs_size = 8, .params_size = 4 }) orelse error.NotRead;
}

test "pdb frame data: a frame without a frame pointer" {
    const f = try parse("$T0 .raSearch = $eip $T0 ^ = $esp $T0 4 + = $ebx $T0 4 - ^ = $esi $T0 8 - ^ = ");
    try testing.expectEqual(frames.Cfa.search, f.rule.cfa);
    try testing.expectEqual(32, f.rule.offset);
    try expectSaved(f.rule, &.{ .{ .ebx, -8 }, .{ .esi, -12 } });
    try testing.expectEqual(frame_data.VirtualFrame{ .offset = -4 }, f.virtual_frame);
}

test "pdb frame data: a frame pointer, and a stack aligned for more" {
    var f = try parse("$T0 $ebp 4 + = $eip $T0 ^ = $esp $T0 4 + = $ebp $T0 4 - ^ =");
    try testing.expectEqual(frames.Cfa.register, f.rule.cfa);
    try testing.expectEqual(frames.Reg.ebp, f.rule.reg);
    try testing.expectEqual(8, f.rule.offset);
    try expectSaved(f.rule, &.{.{ .ebp, -8 }});
    try testing.expectEqual(frame_data.VirtualFrame{ .offset = -4 }, f.virtual_frame);

    f = try parse("$T1 $ebp 4 + = $T0 $T1 12 - 16 @ = $eip $T1 ^ = $esp $T1 4 + = $ebp $T1 4 - ^ = $edi $T1 8 - ^ =");
    try testing.expectEqual(8, f.rule.offset);
    try expectSaved(f.rule, &.{ .{ .ebp, -8 }, .{ .edi, -12 } });
    try testing.expectEqual(frame_data.VirtualFrame{ .offset = -16, .alignment = 16 }, f.virtual_frame);

    // as Microsoft's compiler writes them
    f = try parse("$T0 $ebp = $eip $T0 4 + ^ = $ebp $T0 ^ = $esp $T0 8 + = ");
    try testing.expectEqual(8, f.rule.offset);
    try expectSaved(f.rule, &.{.{ .ebp, -8 }});
    try testing.expectEqual(frame_data.VirtualFrame{ .offset = -8 }, f.virtual_frame);
}

test "pdb frame data: programs that say nothing known" {
    for ([_][]const u8{
        "",
        "=",
        "$T0",
        "1 2 =",
        "$T0 .raSearch =",
        "$eip .raSearch 4 + ^ =",
        "$eip $ebp ^ ^ =",
        "$eip $T5 ^ =",
        "$eip $ebp 9223372036854775807 + ^ =",
        "$eip $ebp 3 @ ^ =",
        "$eip $ebp bad + ^ =",
        "$eip 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1",
    }) |program| try testing.expectEqual(null, frame_data.parse(program, .{}));
}

test "pdb frame data: a register of an unknown place is as it was" {
    const f = try parse("$T0 .raSearch = $eip $T0 ^ = $ebx $T9 ^ = $esi $ebp ^ =");
    try expectSaved(f.rule, &.{});
}
