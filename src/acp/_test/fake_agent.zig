//! Tests: a client and its session against a fake agent, each side
//! writing its lines into a byte stream the other reads, as the agent's
//! standard streams carry them. The agent starts, makes a session, and
//! for each prompt does what its text says: `edit` asks to change a file,
//! writes it through the client and ends; `read` reads a file through the
//! client and says its text; `wait` asks and waits until canceled.

const std = @import("std");
const jsonrpc = @import("../../jsonrpc/__root__.zig");
const Lines = @import("../../mcp/Lines.zig");
const Client = @import("../Client.zig");
const Session = @import("../Session.zig");
const types = @import("../types.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const testing = std.testing;

const Agent = struct {
    gpa: Allocator,
    in: Lines = .{},
    /// What it writes, for the client to read.
    out: std.ArrayList(u8) = .empty,
    /// The prompt being answered, waiting for a request's answer.
    turn: ?i64 = null,
    next: i64 = 100,

    fn deinit(self: *Agent) void {
        self.in.deinit(self.gpa);
        self.out.deinit(self.gpa);
    }

    fn write(self: *Agent, body: []u8) !void {
        defer self.gpa.free(body);
        try self.out.appendSlice(self.gpa, body);
        try self.out.append(self.gpa, '\n');
    }

    fn update(self: *Agent, u: anytype) !void {
        try self.write(try jsonrpc.notification(self.gpa, "session/update", .{ .sessionId = "s1", .update = u }));
    }

    fn ask(self: *Agent, method: []const u8, params: anytype) !void {
        self.next += 1;
        try self.write(try jsonrpc.request(self.gpa, .{ .number = self.next }, method, params));
    }

    fn end(self: *Agent, reason: []const u8) !void {
        try self.write(try jsonrpc.response(self.gpa, .{ .number = self.turn orelse return error.NoTurn }, .{ .stopReason = reason }));
        self.turn = null;
    }

    /// Reads what the client wrote, and answers.
    fn take(self: *Agent, bytes: []const u8) !void {
        try self.in.feed(self.gpa, bytes);
        while (self.in.next()) |line| {
            var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
            defer arena_state.deinit();
            try self.message(arena_state.allocator(), try jsonrpc.parse(arena_state.allocator(), line));
        }
    }

    fn message(self: *Agent, arena: Allocator, msg: jsonrpc.Message) !void {
        switch (msg) {
            .request => |r| {
                const id = r.id.number;
                if (std.mem.eql(u8, r.method, "initialize")) {
                    // a broken line first, which the client passes over
                    try self.out.appendSlice(self.gpa, "{not json\n");
                    return self.write(try jsonrpc.response(self.gpa, r.id, .{ .protocolVersion = 1, .agentInfo = .{ .name = "fake", .version = "1.0" } }));
                }
                if (std.mem.eql(u8, r.method, "session/new")) {
                    const cwd = types.optString(r.params, "cwd") orelse return error.NoCwd;
                    try testing.expectEqualStrings("/p", cwd);
                    return self.write(try jsonrpc.response(self.gpa, r.id, .{ .sessionId = "s1" }));
                }
                try testing.expectEqualStrings("session/prompt", r.method);
                self.turn = id;
                const blocks = types.get(r.params, "prompt") orelse return error.NoPrompt;
                const said = types.optString(blocks.array.items[0], "text") orelse return error.NoPrompt;
                try self.update(.{ .sessionUpdate = "agent_message_chunk", .content = .{ .type = "text", .text = "On it." } });
                if (std.mem.eql(u8, said, "edit")) {
                    try self.update(.{ .sessionUpdate = "tool_call", .toolCallId = "t1", .title = "Edit a.txt", .kind = "edit", .status = "pending", .content = .{.{ .type = "diff", .path = "/p/a.txt", .oldText = "a\n", .newText = "b\n" }} });
                    return self.ask("session/request_permission", .{ .sessionId = "s1", .toolCall = .{ .toolCallId = "t1" }, .options = .{
                        .{ .optionId = "ok", .name = "Allow", .kind = "allow_once" },
                        .{ .optionId = "no", .name = "Reject", .kind = "reject_once" },
                    } });
                }
                if (std.mem.eql(u8, said, "read")) return self.ask("fs/read_text_file", .{ .sessionId = "s1", .path = "/p/a.txt", .line = 2, .limit = 1 });
                try self.update(.{ .sessionUpdate = "tool_call", .toolCallId = "t2", .title = "Run", .kind = "execute", .status = "in_progress" });
                return self.ask("session/request_permission", .{ .sessionId = "s1", .toolCall = .{ .toolCallId = "t2" }, .options = .{.{ .optionId = "ok", .name = "Allow", .kind = "allow_once" }} });
            },
            .notification => |n| {
                try testing.expectEqualStrings("session/cancel", n.method);
                return self.end("cancelled");
            },
            .response => |r| {
                const res = r.result orelse return error.Failed;
                if (types.get(res, "outcome")) |o| {
                    const outcome = types.optString(o, "outcome") orelse return error.NoOutcome;
                    // the answer to a canceled turn's question comes before the cancel
                    if (std.mem.eql(u8, outcome, "cancelled")) return;
                    try testing.expectEqualStrings("ok", types.optString(o, "optionId") orelse return error.NoOption);
                    return self.ask("fs/write_text_file", .{ .sessionId = "s1", .path = "/p/a.txt", .content = "b\n" });
                }
                if (types.optString(res, "content")) |c| {
                    try self.update(.{ .sessionUpdate = "agent_message_chunk", .content = .{ .type = "text", .text = try arena.print(" Line 2 is {s}", .{c}) } });
                    return self.end("end_turn");
                }
                try self.update(.{ .sessionUpdate = "tool_call_update", .toolCallId = "t1", .status = "completed" });
                try self.update(.{ .sessionUpdate = "plan", .entries = .{.{ .content = "Edit a.txt", .priority = "high", .status = "completed" }} });
                return self.end("end_turn");
            },
        }
    }
};

/// The client's side: what it does with each event, as an editor would.
const Editor = struct {
    gpa: Allocator,
    client: Client,
    session: Session,
    in: Lines = .{},
    out: std.ArrayList(u8) = .empty,
    file: []const u8 = "a\nsecond\n",
    written: ?[]u8 = null,
    agent_name: []u8 = "",

    fn deinit(self: *Editor) void {
        self.client.deinit();
        self.session.deinit();
        self.in.deinit(self.gpa);
        self.out.deinit(self.gpa);
        if (self.written) |w| self.gpa.free(w);
        self.gpa.free(self.agent_name);
    }

    fn write(self: *Editor, body: []u8) !void {
        defer self.gpa.free(body);
        try self.out.appendSlice(self.gpa, body);
        try self.out.append(self.gpa, '\n');
    }

    fn take(self: *Editor, bytes: []const u8) !void {
        try self.in.feed(self.gpa, bytes);
        while (self.in.next()) |line| {
            var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            switch (try self.client.handle(arena, line)) {
                .none, .authenticated => {},
                .reply => |r| try self.write(try self.gpa.dupe(u8, r)),
                .started => |a| {
                    self.agent_name = try self.gpa.dupe(u8, a.name);
                    try self.write(try self.client.newSession(self.gpa, "/p", &.{}));
                },
                .session => |m| try self.session.setId(m.id),
                .turn_ended => |t| self.session.ended(t.reason),
                .failed => return error.Failed,
                .update => |u| try self.session.apply(u.update),
                .permission => |p| try self.session.ask(p.id, p.tool, p.options),
                .read_file => |r| {
                    var it = std.mem.splitScalar(u8, self.file, '\n');
                    for (1..(r.line orelse 1)) |_| _ = it.next();
                    try self.write(try Client.answerRead(self.gpa, r.id, it.next() orelse ""));
                },
                .create_terminal, .terminal, .options, .mode, .sessions => return error.NotOffered,
                .write_file => |w| {
                    if (self.written) |old| self.gpa.free(old);
                    self.written = try self.gpa.dupe(u8, w.content);
                    try self.write(try Client.answerWrite(self.gpa, w.id));
                },
            }
        }
    }

    fn prompt(self: *Editor, said: []const u8) !void {
        try self.session.prompted(said);
        try self.write(try self.client.prompt(self.gpa, self.session.id, &.{.{ .text = said }}));
    }
};

/// Moves what each side wrote to the other until neither writes more.
fn pump(e: *Editor, a: *Agent) !void {
    for (0..100) |_| {
        if (e.out.items.len == 0 and a.out.items.len == 0) return;
        const to_agent = try e.out.toOwnedSlice(e.gpa);
        defer e.gpa.free(to_agent);
        try a.take(to_agent);
        const to_editor = try a.out.toOwnedSlice(a.gpa);
        defer a.gpa.free(to_editor);
        try e.take(to_editor);
    }
    return error.NeverQuiet;
}

test "acp client: a session with a fake agent" {
    const gpa = testing.allocator;
    var e: Editor = .{ .gpa = gpa, .client = .init(gpa), .session = .init(gpa) };
    defer e.deinit();
    var a: Agent = .{ .gpa = gpa };
    defer a.deinit();

    try e.write(try e.client.initialize(gpa, .{ .name = "test", .title = "Test", .version = "1" }, .{ .read_files = true, .write_files = true }));
    try pump(&e, &a);
    try testing.expectEqualStrings("fake", e.agent_name);
    try testing.expectEqualStrings("s1", e.session.id);

    // an edit, asked and allowed, written through the client
    try e.prompt("edit");
    try pump(&e, &a);
    try testing.expect(e.session.running);
    const asked = e.session.askedAbout("t1") orelse return error.NotAsked;
    try testing.expectEqualStrings("b\n", (e.session.tool("t1") orelse return error.Missing).content[0].diff.new_text);
    const id = asked.id;
    try e.write((try e.session.answer(gpa, id, "ok")) orelse return error.NotAsked);
    try pump(&e, &a);
    try testing.expectEqualStrings("b\n", e.written orelse return error.NotWritten);
    try testing.expectEqual(types.ToolStatus.completed, (e.session.tool("t1") orelse return error.Missing).status);
    try testing.expectEqual(@as(usize, 1), e.session.plans.items[0].value.content.items.len);
    try testing.expect(!e.session.running);
    try testing.expectEqual(@as(?types.StopReason, .end_turn), e.session.last_stop);

    // a read through the client
    try e.prompt("read");
    try pump(&e, &a);
    const last = e.session.entries.items[e.session.entries.items.len - 1];
    try testing.expectEqualStrings("On it. Line 2 is second", e.session.messages.items[last.message].text.items);

    // canceled while it asks
    try e.prompt("wait");
    try pump(&e, &a);
    try testing.expect(e.session.askedAbout("t2") != null);
    var answers: std.ArrayList([]u8) = .empty;
    defer answers.deinit(gpa);
    try e.session.cancel(gpa, &answers);
    for (answers.items) |b| try e.write(b);
    try e.write(try Client.cancel(gpa, e.session.id));
    try pump(&e, &a);
    try testing.expect(!e.session.running);
    try testing.expectEqual(@as(?types.StopReason, .cancelled), e.session.last_stop);
    try testing.expect((e.session.tool("t2") orelse return error.Missing).canceled);
}
