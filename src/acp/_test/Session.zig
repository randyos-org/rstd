//! Tests: a session made from its updates.

const std = @import("std");
const rstd = @import("rstd");
const Session = rstd.acp.Session;
const types = rstd.acp.types;

const testing = std.testing;

fn text(t: []const u8) types.Chunk {
    return .{ .content = .{ .text = t } };
}

test "acp session: chunks joined into messages" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try s.prompted("Fix it");
    try s.apply(.{ .agent_thought = text("Think") });
    try s.apply(.{ .agent_thought = text("ing.") });
    try s.apply(.{ .agent_message = text("I'll ") });
    try s.apply(.{ .agent_message = text("look.") });
    // a tool call between ends a message
    try s.apply(.{ .tool_call = .{ .id = "t1", .title = "Read", .kind = .read } });
    try s.apply(.{ .agent_message = text("Done.") });
    // chunks of one ID go together whatever comes between
    try s.apply(.{ .agent_message = .{ .content = .{ .text = "A" }, .message_id = "m" } });
    try s.apply(.{ .agent_thought = text("x") });
    try s.apply(.{ .agent_message = .{ .content = .{ .text = "B" }, .message_id = "m" } });
    try s.apply(.{ .other = "usage_update" });

    const e = s.entries.items;
    try testing.expectEqual(@as(usize, 7), e.len);
    try testing.expectEqual(Session.Role.user, s.messages.items[e[0].message].role);
    try testing.expectEqualStrings("Thinking.", s.messages.items[e[1].message].text.items);
    try testing.expectEqualStrings("I'll look.", s.messages.items[e[2].message].text.items);
    try testing.expect(e[3] == .tool);
    try testing.expectEqualStrings("Done.", s.messages.items[e[4].message].text.items);
    try testing.expectEqualStrings("AB", s.messages.items[e[5].message].text.items);
    try testing.expectEqualStrings("x", s.messages.items[e[6].message].text.items);
    try testing.expect(s.running);
    s.ended(.end_turn);
    try testing.expect(!s.running);
    try testing.expectEqual(@as(?types.StopReason, .end_turn), s.last_stop);
}

test "acp session: tool calls merged, plans replaced" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    const diff: types.ToolContent = .{ .diff = .{ .path = "/p/a.zig", .old_text = "a\n", .new_text = "b\n" } };
    try s.apply(.{ .tool_call = .{ .id = "t1", .title = "Edit a.zig", .kind = .edit, .status = .pending, .content = &.{diff}, .locations = &.{.{ .path = "/p/a.zig", .line = 1 }} } });
    try s.apply(.{ .tool_call_update = .{ .id = "t1", .status = .in_progress } });
    const t = s.tool("t1") orelse return error.Missing;
    try testing.expectEqualStrings("Edit a.zig", t.title);
    try testing.expectEqual(types.ToolKind.edit, t.kind);
    try testing.expectEqual(types.ToolStatus.in_progress, t.status);
    try testing.expectEqualStrings("b\n", t.content[0].diff.new_text);
    try testing.expectEqual(@as(?u32, 1), t.locations[0].line);
    // new content replaces the old
    try s.apply(.{ .tool_call_update = .{ .id = "t1", .status = .completed, .content = &.{.{ .content = .{ .text = "ok" } }} } });
    const done = s.tool("t1") orelse return error.Missing;
    try testing.expectEqual(@as(usize, 1), done.content.len);
    try testing.expectEqualStrings("ok", done.content[0].content.text);
    try testing.expect(!done.open());
    try testing.expectEqual(@as(usize, 1), s.entries.items.len);

    try s.apply(.{ .plan = .{ .content = .{ .items = &.{ .{ .content = "One" }, .{ .content = "Two", .status = .completed } } } } });
    try s.apply(.{ .plan = .{ .content = .{ .items = &.{.{ .content = "Only", .priority = .high }} } } });
    try testing.expectEqual(@as(usize, 1), s.plans.items[0].value.content.items.len);
    try testing.expectEqualStrings("Only", s.plans.items[0].value.content.items[0].content);
}

test "acp session: permissions answered and canceled" {
    const gpa = testing.allocator;
    var s: Session = .init(gpa);
    defer s.deinit();
    try s.prompted("go");
    const opts = [_]types.PermissionOption{ .{ .id = "yes", .name = "Allow", .kind = .allow_once }, .{ .id = "no", .name = "Reject", .kind = .reject_once } };
    try s.ask(.{ .number = 7 }, .{ .id = "t1", .title = "Run ls", .kind = .execute }, &opts);
    try s.ask(.{ .string = "p2" }, .{ .id = "t2", .title = "Write" }, &opts);
    try testing.expectEqualStrings("Run ls", (s.tool("t1") orelse return error.Missing).title);
    try testing.expect(s.askedAbout("t2") != null);
    // an option not offered is refused
    try testing.expect(try s.answer(gpa, .{ .number = 7 }, "maybe") == null);
    const body = (try s.answer(gpa, .{ .number = 7 }, "yes")) orelse return error.Missing;
    defer gpa.free(body);
    try testing.expect(std.mem.find(u8, body, "\"optionId\":\"yes\"") != null);
    try testing.expect(s.askedAbout("t1") == null);
    try testing.expect(try s.answer(gpa, .{ .number = 7 }, "yes") == null);

    var out: std.ArrayList([]u8) = .empty;
    defer {
        for (out.items) |b| gpa.free(b);
        out.deinit(gpa);
    }
    try s.cancel(gpa, &out);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expect(std.mem.find(u8, out.items[0], "\"id\":\"p2\"") != null);
    try testing.expect(std.mem.find(u8, out.items[0], "\"cancelled\"") != null);
    try testing.expectEqual(@as(usize, 0), s.asked.items.len);
    try testing.expect((s.tool("t1") orelse return error.Missing).canceled);
    try testing.expect(s.canceling and s.running);
    s.ended(.cancelled);
    try testing.expect(!s.canceling);
}
