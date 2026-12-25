const std = @import("std");
const Server = @import("../Server.zig");
const Client = @import("../Client.zig");

const testing = std.testing;

test "dap server: a client's request is read, and its answer is the client's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var client: Client = .init(testing.allocator);
    defer client.deinit();
    var server: Server = .{};

    const r = (try Server.read(a, try client.evaluate(a, "x", 3, .watch))) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("evaluate", r.command);
    const args = r.arguments orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(i64, 3), args.object.get("frameId").?.integer);

    const got = try client.handle(a, try server.respond(a, r, .{ .result = "7", .variablesReference = 0 }));
    try testing.expectEqualStrings("7", got.answered.result.evaluated.result);

    const again = (try Server.read(a, try client.threads(a))) orelse return error.TestUnexpectedResult;
    const no = try client.handle(a, try server.fail(a, again, "it runs"));
    try testing.expectEqualStrings("it runs", no.failed.message);
    try testing.expect(try client.handle(a, try server.event(a, "initialized", null)) == .event);
    try testing.expectEqual(@as(i64, 4), server.next_seq);
}

test "dap server: what is no request is passed over" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][]const u8{ "{", "[]", "{\"seq\":1,\"type\":\"event\",\"event\":\"x\"}" }) |body| try testing.expect(try Server.read(a, body) == null);
}

test "dap server: text that is no UTF-8 is made so" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqualStrings("a\u{fffd}b", try Server.validText(a, "a\xffb"));
    const same = "na\u{ef}ve";
    try testing.expect((try Server.validText(a, same)).ptr == same.ptr);
}
