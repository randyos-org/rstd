//! Tests: requests, responses and events written and read back, with
//! members not known passed over.

const std = @import("std");
const messages = @import("../messages.zig");
const member = @import("member.zig").member;

const testing = std.testing;

test "dap messages: written and read back" {
    const gpa = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const req = try messages.request(gpa, 1, "threads", null);
    defer gpa.free(req);
    try testing.expectEqualStrings("{\"seq\":1,\"type\":\"request\",\"command\":\"threads\"}", req);
    const r = (try messages.parse(arena, req)).request;
    try testing.expectEqual(1, r.seq);
    try testing.expectEqualStrings("threads", r.command);
    try testing.expect(r.arguments == null);

    const with = try messages.request(gpa, 2, "scopes", .{ .frameId = 7 });
    defer gpa.free(with);
    const wr = (try messages.parse(arena, with)).request;
    try testing.expectEqual(7, (try member(wr.arguments, &.{"frameId"})).integer);

    const res = try messages.response(gpa, 3, 2, "scopes", .{ .scopes = &[_]u8{} });
    defer gpa.free(res);
    const rr = (try messages.parse(arena, res)).response;
    try testing.expect(rr.success);
    try testing.expectEqual(2, rr.request_seq);
    try testing.expectEqualStrings("scopes", rr.command);
    try testing.expect(rr.body != null and rr.message == null);

    const bare = try messages.response(gpa, 4, 3, "next", null);
    defer gpa.free(bare);
    try testing.expectEqualStrings("{\"seq\":4,\"type\":\"response\",\"request_seq\":3,\"success\":true,\"command\":\"next\"}", bare);

    const bad = try messages.errorResponse(gpa, 5, 4, "launch", "no program");
    defer gpa.free(bad);
    const br = (try messages.parse(arena, bad)).response;
    try testing.expect(!br.success);
    try testing.expectEqualStrings("no program", br.message orelse return error.TestMissingMember);
    try testing.expectEqualStrings("no program", (try member(br.body, &.{ "error", "format" })).string);

    const ev = try messages.event(gpa, 6, "stopped", .{ .reason = "breakpoint", .threadId = 1 });
    defer gpa.free(ev);
    const er = (try messages.parse(arena, ev)).event;
    try testing.expectEqual(6, er.seq);
    try testing.expectEqualStrings("stopped", er.event);
    try testing.expectEqual(1, (try member(er.body, &.{"threadId"})).integer);
}

test "dap messages: members not known passed over, others refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ev = (try messages.parse(a, "{\"seq\":9,\"type\":\"event\",\"event\":\"output\",\"extra\":[1,{}],\"body\":{\"output\":\"x\"}}")).event;
    try testing.expectEqualStrings("output", ev.event);
    try testing.expectError(error.NotJson, messages.parse(a, "{"));
    try testing.expectError(error.NotAMessage, messages.parse(a, "[]"));
    try testing.expectError(error.NotAMessage, messages.parse(a, "{\"seq\":1}"));
    try testing.expectError(error.NotAMessage, messages.parse(a, "{\"seq\":1,\"type\":\"reverse\"}"));
    try testing.expectError(error.NotAMessage, messages.parse(a, "{\"seq\":1,\"type\":\"response\",\"request_seq\":1,\"command\":\"x\"}"));
}
