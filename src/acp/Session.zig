//! What a client shows of one session of the Agent Client Protocol, made
//! from its updates: the transcript in order (the user's prompts, the
//! agent's messages and thoughts, each joined from its chunks, the tool
//! calls and the notices), the plans, the commands, the title, the usage, each tool call with its updates merged in, the
//! permission requests not yet answered, and the turn. Everything is
//! copied into the session's own memory.

const std = @import("std");
const jsonrpc = @import("../jsonrpc/__root__.zig");
const Client = @import("Client.zig");
const types = @import("types.zig");
const updates = @import("updates.zig");
const config = @import("options.zig");

const Allocator = std.mem.Allocator;
const Session = @This();

pub const Role = enum { user, agent, thought };

pub const Message = struct {
    role: Role,
    /// The `messageId` its chunks gave; empty for none.
    id: []u8,
    text: std.ArrayList(u8) = .empty,
};

/// A tool call as it stands, in its own arena, which each update makes
/// anew.
pub const Tool = struct {
    arena: std.heap.ArenaAllocator,
    id: []const u8 = "",
    title: []const u8 = "",
    kind: types.ToolKind = .other,
    status: types.ToolStatus = .pending,
    content: []const types.ToolContent = &.{},
    locations: []const types.Location = &.{},
    /// Set when the client canceled the turn before the call ended.
    canceled: bool = false,

    /// Whether it may still change: neither done nor failed nor canceled.
    pub fn open(self: *const Tool) bool {
        return !self.canceled and (self.status == .pending or self.status == .in_progress);
    }
};

/// A place in the transcript: a message, a tool call or a notice, by index.
pub const Entry = union(enum) { message: usize, tool: usize, notice: usize };

/// A value with its strings in an arena of its own.
fn Kept(comptime T: type) type {
    return struct { arena: std.heap.ArenaAllocator, value: T };
}

/// A permission request not yet answered, in its own arena.
pub const Asked = struct {
    arena: std.heap.ArenaAllocator,
    id: jsonrpc.Id,
    tool: []const u8,
    options: []const types.PermissionOption,
};

gpa: Allocator,
/// The agent's ID of the session; empty until it is made.
id: []u8 = "",
entries: std.ArrayList(Entry) = .empty,
messages: std.ArrayList(Message) = .empty,
tools: std.ArrayList(Tool) = .empty,
notices: std.ArrayList(Kept(updates.Notice)) = .empty,
/// The plans in the order they came, each with an ID of its own.
plans: std.ArrayList(Kept(updates.Plan)) = .empty,
commands_arena: std.heap.ArenaAllocator,
commands: []const updates.Command = &.{},
/// The title the agent gave the session; empty for none.
title: []u8 = "",
/// Its cost's currency in `currency`.
usage: ?updates.Usage = null,
currency: []u8 = "",
options_arena: std.heap.ArenaAllocator,
/// The session's options as the agent orders them; its modes, as the one
/// option, where it gives modes only.
options: []config.Option = &.{},
/// Whether `options` are the modes, set by `session/set_mode`.
modes: bool = false,
asked: std.ArrayList(Asked) = .empty,
/// Whether a turn runs, and how the last one ended.
running: bool = false,
canceling: bool = false,
last_stop: ?types.StopReason = null,
/// Counts every change, for a view to see one.
version: u64 = 0,

pub fn init(gpa: Allocator) Session {
    return .{ .gpa = gpa, .commands_arena = .init(gpa), .options_arena = .init(gpa) };
}

pub fn deinit(self: *Session) void {
    const gpa = self.gpa;
    gpa.free(self.id);
    for (self.messages.items) |*m| {
        gpa.free(m.id);
        m.text.deinit(gpa);
    }
    self.messages.deinit(gpa);
    for (self.tools.items) |*t| t.arena.deinit();
    self.tools.deinit(gpa);
    self.entries.deinit(gpa);
    for (self.notices.items) |*n| n.arena.deinit();
    self.notices.deinit(gpa);
    for (self.plans.items) |*p| p.arena.deinit();
    self.plans.deinit(gpa);
    self.commands_arena.deinit();
    gpa.free(self.title);
    gpa.free(self.currency);
    self.options_arena.deinit();
    for (self.asked.items) |*a| a.arena.deinit();
    self.asked.deinit(gpa);
}

/// Takes the session's ID once it is made.
pub fn setId(self: *Session, id: []const u8) Allocator.Error!void {
    const copy = try self.gpa.dupe(u8, id);
    self.gpa.free(self.id);
    self.id = copy;
    self.version += 1;
}

/// A prompt sent: its text in the transcript, and a turn begun.
pub fn prompted(self: *Session, text: []const u8) Allocator.Error!void {
    const m = try self.newMessage(.user, "");
    try m.text.appendSlice(self.gpa, text);
    self.running = true;
    self.canceling = false;
    self.last_stop = null;
}

/// The turn ended as the agent says.
pub fn ended(self: *Session, reason: types.StopReason) void {
    self.running = false;
    self.canceling = false;
    self.last_stop = reason;
    self.version += 1;
}

/// Takes the update `u`.
pub fn apply(self: *Session, u: types.Update) Allocator.Error!void {
    self.version += 1;
    switch (u) {
        .user_message => |c| try self.chunk(.user, c),
        .agent_message => |c| try self.chunk(.agent, c),
        .agent_thought => |c| try self.chunk(.thought, c),
        .tool_call, .tool_call_update => |t| try self.mergeTool(t),
        .plan => |p| try self.setPlan(p),
        .plan_removed => |id| for (self.plans.items, 0..) |*p, i| {
            if (!std.mem.eql(u8, p.value.id, id)) continue;
            p.arena.deinit();
            _ = self.plans.orderedRemove(i);
            break;
        },
        .commands => |list| try self.setCommands(list),
        .title => |t| {
            const copy = try self.gpa.dupe(u8, t);
            self.gpa.free(self.title);
            self.title = copy;
        },
        .usage => |x| {
            const copy = try self.gpa.dupe(u8, if (x.cost) |c| c.currency else "");
            self.gpa.free(self.currency);
            self.currency = copy;
            self.usage = .{ .used = x.used, .size = x.size, .cost = if (x.cost) |c| .{ .amount = c.amount, .currency = copy } else null };
        },
        .notice => |n| try self.addNotice(n),
        .options => |o| try self.setOptions(o),
        .mode => |m| try self.setMode(m),
        .other => {},
    }
}

/// Takes what the session starts with: its options, else its modes.
pub fn setState(self: *Session, state: config.State) Allocator.Error!void {
    if (state.options.len != 0) return self.setOptions(state.options);
    const m = state.modes orelse return self.setOptions(&.{});
    try self.setOptions(&.{m});
    self.modes = true;
}

/// Takes the options as they are now, which replace those before.
pub fn setOptions(self: *Session, list: []const config.Option) Allocator.Error!void {
    var next: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer next.deinit();
    const copy = try config.copy(next.allocator(), list);
    self.options_arena.deinit();
    self.options_arena = next;
    self.options = copy;
    self.modes = false;
    self.version += 1;
}

/// The session is in the mode `mode` now; nothing where it has options,
/// which say so themselves.
pub fn setMode(self: *Session, mode: []const u8) Allocator.Error!void {
    if (!self.modes or self.options.len != 1) return;
    switch (self.options[0].value) {
        .select => |*s| s.current = try self.options_arena.allocator().dupe(u8, mode),
        .boolean => return,
    }
    self.version += 1;
}

/// The plan `p` in place of the one of its ID, or after the others.
fn setPlan(self: *Session, p: updates.Plan) Allocator.Error!void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const copy = try p.copy(arena.allocator());
    for (self.plans.items) |*old| if (std.mem.eql(u8, old.value.id, p.id)) {
        old.arena.deinit();
        old.* = .{ .arena = arena, .value = copy };
        return;
    };
    try self.plans.append(self.gpa, .{ .arena = arena, .value = copy });
}

fn setCommands(self: *Session, list: []const updates.Command) Allocator.Error!void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const copy = try a.alloc(updates.Command, list.len);
    for (list, copy) |x, *c| c.* = .{ .name = try a.dupe(u8, x.name), .description = try a.dupe(u8, x.description), .hint = if (x.hint) |h| try a.dupe(u8, h) else null };
    self.commands_arena.deinit();
    self.commands_arena = arena;
    self.commands = copy;
}

fn addNotice(self: *Session, n: updates.Notice) Allocator.Error!void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const copy: updates.Notice = .{ .severity = n.severity, .title = try a.dupe(u8, n.title), .description = try a.dupe(u8, n.description) };
    try self.entries.ensureUnusedCapacity(self.gpa, 1);
    try self.notices.append(self.gpa, .{ .arena = arena, .value = copy });
    self.entries.appendAssumeCapacity(.{ .notice = self.notices.items.len - 1 });
}

fn chunk(self: *Session, role: Role, c: types.Chunk) Allocator.Error!void {
    const text = switch (c.content) {
        .text => |t| t,
        .resource_link => |l| l.name,
        .resource => |r| r.text orelse r.uri,
        .image => "[image]",
        .audio => "[audio]",
        .other => return,
    };
    const m = try self.messageFor(role, c.message_id orelse "");
    try m.text.appendSlice(self.gpa, text);
}

/// The message a chunk goes on: the one of its ID, else the last entry if
/// it is a message of the same role and no ID, else a new one.
fn messageFor(self: *Session, role: Role, id: []const u8) Allocator.Error!*Message {
    if (id.len != 0) {
        var i = self.messages.items.len;
        while (i > 0) {
            i -= 1;
            const m = &self.messages.items[i];
            if (m.role == role and std.mem.eql(u8, m.id, id)) return m;
        }
    } else if (self.entries.items.len != 0) switch (self.entries.items[self.entries.items.len - 1]) {
        .message => |i| {
            const m = &self.messages.items[i];
            if (m.role == role and m.id.len == 0) return m;
        },
        .tool, .notice => {},
    };
    return self.newMessage(role, id);
}

fn newMessage(self: *Session, role: Role, id: []const u8) Allocator.Error!*Message {
    try self.entries.ensureUnusedCapacity(self.gpa, 1);
    try self.messages.ensureUnusedCapacity(self.gpa, 1);
    const owned = try self.gpa.dupe(u8, id);
    self.entries.appendAssumeCapacity(.{ .message = self.messages.items.len });
    self.messages.appendAssumeCapacity(.{ .role = role, .id = owned });
    self.version += 1;
    return &self.messages.items[self.messages.items.len - 1];
}

/// The tool call of `id`.
pub fn tool(self: *Session, id: []const u8) ?*Tool {
    for (self.tools.items) |*t| if (std.mem.eql(u8, t.id, id)) return t;
    return null;
}

/// Merges `u` into its tool call, which it makes if it is new.
fn mergeTool(self: *Session, u: types.ToolUpdate) Allocator.Error!void {
    const old = self.tool(u.id);
    var next: Tool = .{ .arena = .init(self.gpa) };
    errdefer next.arena.deinit();
    const a = next.arena.allocator();
    next.id = try a.dupe(u8, u.id);
    if (old) |o| {
        next.kind = o.kind;
        next.status = o.status;
        next.canceled = o.canceled;
    }
    next.title = try a.dupe(u8, u.title orelse if (old) |o| o.title else "");
    if (u.kind) |k| next.kind = k;
    if (u.status) |s| next.status = s;
    next.content = try copyContent(a, u.content orelse if (old) |o| o.content else &.{});
    next.locations = try copyLocations(a, u.locations orelse if (old) |o| o.locations else &.{});
    if (old) |o| {
        o.arena.deinit();
        o.* = next;
        return;
    }
    try self.entries.ensureUnusedCapacity(self.gpa, 1);
    try self.tools.append(self.gpa, next);
    self.entries.appendAssumeCapacity(.{ .tool = self.tools.items.len - 1 });
}

fn copyContent(a: Allocator, list: []const types.ToolContent) Allocator.Error![]const types.ToolContent {
    const out = try a.alloc(types.ToolContent, list.len);
    for (list, out) |c, *o| o.* = switch (c) {
        .content => |b| .{ .content = try copyBlock(a, b) },
        .diff => |d| .{ .diff = .{
            .path = try a.dupe(u8, d.path),
            .old_text = if (d.old_text) |t| try a.dupe(u8, t) else null,
            .new_text = try a.dupe(u8, d.new_text),
        } },
        .terminal => |t| .{ .terminal = try a.dupe(u8, t) },
        .other => .other,
    };
    return out;
}

fn copyBlock(a: Allocator, b: types.Content) Allocator.Error!types.Content {
    return switch (b) {
        .text => |t| .{ .text = try a.dupe(u8, t) },
        .resource_link => |l| .{ .resource_link = .{ .uri = try a.dupe(u8, l.uri), .name = try a.dupe(u8, l.name) } },
        .resource => |r| .{ .resource = .{ .uri = try a.dupe(u8, r.uri), .text = if (r.text) |t| try a.dupe(u8, t) else null } },
        .image, .audio, .other => b,
    };
}

fn copyLocations(a: Allocator, list: []const types.Location) Allocator.Error![]const types.Location {
    const out = try a.alloc(types.Location, list.len);
    for (list, out) |l, *o| o.* = .{ .path = try a.dupe(u8, l.path), .line = l.line };
    return out;
}

/// A permission request of the agent's: kept until answered, its tool
/// call merged with what it gives.
pub fn ask(self: *Session, id: jsonrpc.Id, call: types.ToolUpdate, opts: []const types.PermissionOption) Allocator.Error!void {
    try self.mergeTool(call);
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const copy = try a.alloc(types.PermissionOption, opts.len);
    for (opts, copy) |o, *c| c.* = .{ .id = try a.dupe(u8, o.id), .name = try a.dupe(u8, o.name), .kind = o.kind };
    const the_id: jsonrpc.Id = switch (id) {
        .number => id,
        .string => |s| .{ .string = try a.dupe(u8, s) },
    };
    try self.asked.append(self.gpa, .{ .arena = arena, .id = the_id, .tool = try a.dupe(u8, call.id), .options = copy });
    self.version += 1;
}

/// The permission request about the tool call `tool_id`, if one is asked.
pub fn askedAbout(self: *const Session, tool_id: []const u8) ?*const Asked {
    for (self.asked.items) |*a| if (std.mem.eql(u8, a.tool, tool_id)) return a;
    return null;
}

/// The answer to permission request `id`: the option of `option_id`,
/// which must be one of its options, or `cancelled` for null; the body to
/// write, in `gpa`, or null where no such request is asked or no such
/// option is given. The request is no longer asked.
pub fn answer(self: *Session, gpa: Allocator, id: jsonrpc.Id, option_id: ?[]const u8) Allocator.Error!?[]u8 {
    const i = for (self.asked.items, 0..) |a, i| {
        if (a.id.eql(id)) break i;
    } else return null;
    const a = &self.asked.items[i];
    if (option_id) |o| {
        for (a.options) |opt| {
            if (std.mem.eql(u8, opt.id, o)) break;
        } else return null;
    }
    const body = try Client.answerPermission(gpa, a.id, option_id);
    var gone = self.asked.orderedRemove(i);
    gone.arena.deinit();
    self.version += 1;
    return body;
}

/// The turn canceled: the open tool calls marked so, and every permission
/// request answered `cancelled`, the bodies appended to `out` in `gpa`.
/// The turn runs until the agent answers the prompt.
pub fn cancel(self: *Session, gpa: Allocator, out: *std.ArrayList([]u8)) Allocator.Error!void {
    for (self.tools.items) |*t| {
        if (t.open()) t.canceled = true;
    }
    for (self.asked.items) |a| {
        const body = try Client.answerPermission(gpa, a.id, null);
        errdefer gpa.free(body);
        try out.append(gpa, body);
    }
    for (self.asked.items) |*a| a.arena.deinit();
    self.asked.clearRetainingCapacity();
    self.canceling = self.running;
    self.version += 1;
}

test {
    _ = @import("_test/Session.zig");
}
