//! The layouts, against what a C compiler makes of microsoft/terminal's
//! `dep/Console/condrv.h` for x86_64 (the commit in `../upstream.txt`).
const std = @import("std");
const messages = @import("../messages.zig");

const expectEqual = std.testing.expectEqual;

test "conserver messages: sizes and offsets" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    try expectEqual(40, @sizeOf(messages.Descriptor));
    try expectEqual(24, @offsetOf(messages.Descriptor, "kind"));
    try expectEqual(8, @sizeOf(messages.CallHeader));
    try expectEqual(12, @sizeOf(messages.CreateObject));
    try expectEqual(40, @offsetOf(messages.Message, "u"));
    try expectEqual(24, @sizeOf(messages.Connection));
    try expectEqual(40, @sizeOf(messages.Complete));
    try expectEqual(16, @offsetOf(messages.Complete, "information"));
    try expectEqual(24, @offsetOf(messages.Complete, "write"));
    try expectEqual(24, @sizeOf(messages.Operation));
    try expectEqual(8, @offsetOf(messages.Operation, "buffer"));
    try expectEqual(8, @sizeOf(messages.ServerInformation));
    try expectEqual(24, @sizeOf(messages.PseudoConsole));
}

test "conserver messages: control codes" {
    const codes = [_]struct { messages.Control, u32 }{
        .{ .read_io, 0x500006 },
        .{ .complete_io, 0x50000B },
        .{ .read_input, 0x50000F },
        .{ .write_output, 0x500013 },
        .{ .set_server_information, 0x50001F },
        .{ .get_server_pid, 0x500023 },
    };
    for (codes) |c| try expectEqual(c[1], @backingInt(c[0]));
}
