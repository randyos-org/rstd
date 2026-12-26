const std = @import("std");
const stop = @import("../stop.zig");

const testing = std.testing;

test "gdbremote stop: replies" {
    const t = stop.parse("T05thread:p1.2;swbreak:;10:7856341200000000;").?;
    try testing.expectEqual(stop.Signal.trap, t.stopped.signal);
    try testing.expectEqualDeep(stop.ThreadId{ .pid = 1, .tid = 2 }, t.stopped.thread.?);
    try testing.expectEqual(.software_breakpoint, std.meta.activeTag(t.stopped.reason));
    var it = t.registers();
    const reg = it.next().?;
    try testing.expectEqual(0x10, reg.number);
    try testing.expectEqualStrings("7856341200000000", reg.hex);
    try testing.expectEqual(null, it.next());

    const w = stop.parse("T05rwatch:ffff8000;core:1;").?;
    try testing.expectEqual(stop.Watch.read, w.stopped.reason.watch.kind);
    try testing.expectEqual(0xffff8000, w.stopped.reason.watch.addr);
    try testing.expectEqual(stop.Signal.int, stop.parse("S02").?.stopped.signal);

    try testing.expectEqualDeep(stop.Reply{ .exited = .{ .code = 0xc0, .pid = 3 } }, stop.parse("Wc0;process:3").?);
    try testing.expectEqualDeep(stop.Reply{ .killed = .{ .signal = @fromBackingInt(9) } }, stop.parse("X09").?);
    try testing.expectEqualDeep(stop.Reply{ .output = "6869" }, stop.parse("O6869").?);
    try testing.expectEqual(.nothing_left, std.meta.activeTag(stop.parse("N").?));
    for ([_][]const u8{ "", "OK", "T", "S0", "Txx", "Wzz", "E01" }) |x| try testing.expectEqual(null, stop.parse(x));
}

test "gdbremote stop: thread names" {
    for ([_]struct { []const u8, stop.ThreadId }{
        .{ "1f", .{ .tid = 0x1f } },
        .{ "-1", .{ .tid = stop.ThreadId.all } },
        .{ "p2.-1", .{ .pid = 2, .tid = stop.ThreadId.all } },
        .{ "pa.b", .{ .pid = 10, .tid = 11 } },
    }) |c| {
        const got = stop.ThreadId.parse(c[0]).?;
        try testing.expectEqualDeep(c[1], got);
        try testing.expectFmt(c[0], "{f}", .{got});
    }
    try testing.expectEqualDeep(stop.ThreadId{ .pid = 3, .tid = stop.ThreadId.all }, stop.ThreadId.parse("p3").?);
    for ([_][]const u8{ "", "p", "p.1", "x" }) |t| try testing.expectEqual(null, stop.ThreadId.parse(t));
}
