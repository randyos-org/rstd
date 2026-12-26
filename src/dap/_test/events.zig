//! Tests: the events a client acts on, read; others passed over.

const std = @import("std");
const events = @import("../events.zig");

const testing = std.testing;

fn readOpt(a: std.mem.Allocator, name: []const u8, body: ?[]const u8) !?events.Event {
    const v = if (body) |b| try std.json.parseFromSliceLeaky(std.json.Value, a, b, .{}) else null;
    return events.read(a, name, v);
}

fn read(a: std.mem.Allocator, name: []const u8, body: ?[]const u8) !events.Event {
    return try readOpt(a, name, body) orelse error.TestUnknownEvent;
}

test "dap events: read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expect((try read(a, "initialized", null)) == .initialized);
    const s = (try read(a, "stopped", "{\"reason\":\"function breakpoint\",\"threadId\":4,\"allThreadsStopped\":true,\"hitBreakpointIds\":[2,3]}")).stopped;
    try testing.expectEqual(.@"function breakpoint", s.reason);
    try testing.expectEqual(4, s.thread);
    try testing.expect(s.all_threads);
    try testing.expectEqualSlices(i64, &.{ 2, 3 }, s.hit_breakpoints);
    const odd = (try read(a, "stopped", "{\"reason\":\"signal\",\"description\":\"SIGINT\"}")).stopped;
    try testing.expectEqual(.other, odd.reason);
    try testing.expectEqualStrings("signal", odd.reason_text);
    try testing.expect(odd.thread == null);
    const c = (try read(a, "continued", "{\"threadId\":1}")).continued;
    try testing.expect(c.all);
    try testing.expect(!(try read(a, "continued", "{\"threadId\":1,\"allThreadsContinued\":false}")).continued.all);
    const t = (try read(a, "thread", "{\"reason\":\"exited\",\"threadId\":9}")).thread;
    try testing.expectEqual(.exited, t.reason);
    const m = (try read(a, "module", "{\"reason\":\"new\",\"module\":{\"id\":1,\"name\":\"k.dll\"}}")).module;
    try testing.expectEqualStrings("k.dll", m.module.name);
    const o = (try read(a, "output", "{\"category\":\"weird\",\"output\":\"hi\\n\"}")).output;
    try testing.expectEqual(.console, o.category);
    try testing.expectEqualStrings("hi\n", o.output);
    const b = (try read(a, "breakpoint", "{\"reason\":\"changed\",\"breakpoint\":{\"id\":2,\"verified\":true}}")).breakpoint;
    try testing.expect(b.breakpoint.verified);
    const p = (try read(a, "process", "{\"name\":\"a.exe\",\"systemProcessId\":77,\"startMethod\":\"launch\",\"pointerSize\":32}")).process;
    try testing.expectEqual(32, p.pointer_size);
    try testing.expectEqualStrings("a.exe", p.name);
    try testing.expectEqual(77, p.id);
    try testing.expect((try read(a, "process", "{\"name\":\"far\",\"isLocalProcess\":false}")).process.id == null);
    try testing.expectEqual(3, (try read(a, "exited", "{\"exitCode\":3}")).exited);
    try testing.expect((try read(a, "terminated", null)) == .terminated);
    // an event not known
    try testing.expect(try readOpt(a, "progressStart", "{\"progressId\":\"x\"}") == null);
    try testing.expectError(error.BadParams, read(a, "exited", "{}"));
}
