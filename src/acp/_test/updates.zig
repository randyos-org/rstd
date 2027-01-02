//! Tests: an agent's plans by ID, its commands, its title, its usage and
//! its notices, as it sends them (agentclientprotocol.com, "Agent Plan",
//! "Slash Commands"; schema 1.39.1) and as a session keeps them.

const std = @import("std");
const rstd = @import("rstd");
const Client = rstd.acp.Client;
const Session = rstd.acp.Session;
const updates = rstd.acp.updates;

const testing = std.testing;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    c: Client,
    s: Session,

    /// Sends the `update` of a `session/update`; false where it is passed over.
    fn send(f: *Fixture, update: []const u8) !bool {
        const a = f.arena.allocator();
        const e = try f.c.handle(a, try a.print("{{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{{\"sessionId\":\"s\",\"update\":{s}}}}}", .{update}));
        if (e == .none) return false;
        try f.s.apply(e.update.update);
        return true;
    }
};

test "acp updates: plans, commands, title, usage and notices" {
    const gpa = testing.allocator;
    var f: Fixture = .{ .arena = .init(gpa), .c = .init(gpa), .s = .init(gpa) };
    defer {
        f.s.deinit();
        f.c.deinit();
        f.arena.deinit();
    }
    const s = &f.s;
    const start = try f.c.initialize(f.arena.allocator(), .{ .name = "r", .title = "R", .version = "1" }, .{ .plans = true, .notices = true });
    try testing.expect(std.mem.find(u8, start, "\"plan\":{},\"session\":{\"notices\":{}}}") != null);

    _ = try f.send("{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"items\",\"planId\":\"plan-1\",\"entries\":[{\"content\":\"Analyze\",\"priority\":\"high\",\"status\":\"pending\"}]}}");
    _ = try f.send("{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"markdown\",\"planId\":\"two\",\"content\":\"## Steps\",\"path\":\"/p/PLAN.md\"}}");
    _ = try f.send("{\"sessionUpdate\":\"plan\",\"entries\":[]}");
    try testing.expectEqual(@as(usize, 3), s.plans.items.len);
    try testing.expectEqualStrings("## Steps", s.plans.items[1].value.content.markdown.text);
    try testing.expectEqualStrings("/p/PLAN.md", s.plans.items[1].value.content.markdown.path orelse return error.Missing);
    // replaced whole, though its type changes
    _ = try f.send("{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"markdown\",\"planId\":\"plan-1\",\"content\":\"- done\",\"path\":null}}");
    try testing.expectEqual(@as(usize, 3), s.plans.items.len);
    try testing.expect(s.plans.items[0].value.content.markdown.path == null);
    _ = try f.send("{\"sessionUpdate\":\"plan_removed\",\"planId\":\"unknown\"}");
    _ = try f.send("{\"sessionUpdate\":\"plan_removed\",\"planId\":\"two\"}");
    try testing.expectEqual(@as(usize, 2), s.plans.items.len);
    try testing.expect(!try f.send("{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"later\",\"planId\":\"x\"}}"));

    _ = try f.send("{\"sessionUpdate\":\"available_commands_update\",\"availableCommands\":[{\"name\":\"web\",\"description\":\"Search the web\",\"input\":{\"hint\":\"query to search for\"}},{\"name\":\"test\",\"description\":\"Run tests\"}]}");
    try testing.expectEqual(@as(usize, 2), s.commands.len);
    try testing.expectEqualStrings("query to search for", s.commands[0].hint orelse return error.Missing);
    try testing.expect(s.commands[1].hint == null);

    _ = try f.send("{\"sessionUpdate\":\"session_info_update\",\"title\":\"A title\"}");
    _ = try f.send("{\"sessionUpdate\":\"session_info_update\",\"updatedAt\":\"2026-12-22T00:00:00Z\"}");
    try testing.expectEqualStrings("A title", s.title);
    _ = try f.send("{\"sessionUpdate\":\"session_info_update\",\"title\":null}");
    try testing.expectEqualStrings("", s.title);

    _ = try f.send("{\"sessionUpdate\":\"usage_update\",\"used\":53000,\"size\":200000,\"cost\":{\"amount\":0.045,\"currency\":\"USD\"}}");
    const u = s.usage orelse return error.Missing;
    try testing.expectEqual(@as(u64, 53000), u.used);
    try testing.expectEqualStrings("USD", (u.cost orelse return error.Missing).currency);
    _ = try f.send("{\"sessionUpdate\":\"usage_update\",\"used\":1,\"size\":2}");
    try testing.expect((s.usage orelse return error.Missing).cost == null);

    _ = try f.send("{\"sessionUpdate\":\"notice\",\"severity\":\"warning\",\"title\":\"Low on tokens\",\"description\":\"Compact soon.\"}");
    _ = try f.send("{\"sessionUpdate\":\"notice\",\"severity\":\"new\",\"title\":\"x\"}");
    try testing.expectEqual(updates.Severity.warning, s.notices.items[0].value.severity);
    try testing.expectEqual(updates.Severity.other, s.notices.items[1].value.severity);
    try testing.expectEqual(@as(usize, 1), s.entries.items[1].notice);
}
