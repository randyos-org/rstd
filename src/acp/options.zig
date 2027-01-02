//! A session's configuration options ("Session Config Options") and its
//! modes ("Session Modes"; schema 1.39.1), which are read as an option of
//! their own, since options supersede them: "Clients that support config
//! options SHOULD use `configOptions` exclusively and ignore `modes`".

const std = @import("std");
const rstd = @import("rstd");
const values = rstd.jsonrpc.values;

const Allocator = std.mem.Allocator;
const Json = std.json.Value;
const get = values.get;
const optString = values.optString;

pub const Category = enum { mode, model, model_config, speed, thought_level, other };

/// A value a select may take; `group` the name of its group, or empty.
pub const Choice = struct { value: []const u8, name: []const u8, description: []const u8 = "", group: []const u8 = "" };

pub const Select = struct { current: []const u8, choices: []const Choice };

pub const Value = union(enum) { select: Select, boolean: bool };

pub const Option = struct {
    id: []const u8,
    name: []const u8,
    description: []const u8 = "",
    category: Category = .other,
    value: Value,

    /// The name of its value now: a choice's, else the value itself.
    pub fn valueName(self: Option) []const u8 {
        return switch (self.value) {
            .boolean => |b| if (b) "on" else "off",
            .select => |s| for (s.choices) |c| {
                if (std.mem.eql(u8, c.value, s.current)) break c.name;
            } else s.current,
        };
    }
};

/// What a session starts with: its options in the agent's order, and its
/// modes as an option of the ID `mode`.
pub const State = struct { options: []const Option = &.{}, modes: ?Option = null };

/// The `configOptions` and `modes` of the answer `v` to a request that
/// makes a session, in `arena`.
pub fn state(arena: Allocator, v: ?Json) Allocator.Error!State {
    return .{ .options = try read(arena, get(v, "configOptions")), .modes = try modes(arena, get(v, "modes")) };
}

/// The options of the array `v`, in `arena`; those of a type not known, or
/// that cannot be read, are left out.
pub fn read(arena: Allocator, v: ?Json) Allocator.Error![]const Option {
    var out: std.ArrayList(Option) = .empty;
    for (itemsOf(v)) |i| {
        const id = optString(i, "id") orelse continue;
        const Type = enum { select, boolean };
        const kind = std.meta.stringToEnum(Type, optString(i, "type") orelse continue) orelse continue;
        const value: Value = switch (kind) {
            .boolean => .{ .boolean = switch (get(i, "currentValue") orelse continue) {
                .bool => |b| b,
                else => continue,
            } },
            .select => .{ .select = .{ .current = optString(i, "currentValue") orelse continue, .choices = try choices(arena, get(i, "options")) } },
        };
        try out.append(arena, .{
            .id = id,
            .name = optString(i, "name") orelse id,
            .description = optString(i, "description") orelse "",
            .category = values.enumOf(Category, i, "category", .other),
            .value = value,
        });
    }
    return out.items;
}

/// A select's choices, one after another whether grouped or not.
fn choices(arena: Allocator, v: ?Json) Allocator.Error![]const Choice {
    var out: std.ArrayList(Choice) = .empty;
    for (itemsOf(v)) |i| {
        if (get(i, "options")) |inner| {
            const group = optString(i, "name") orelse optString(i, "group") orelse "";
            for (itemsOf(inner)) |x| try addChoice(arena, &out, x, group);
        } else try addChoice(arena, &out, i, "");
    }
    return out.items;
}

fn addChoice(arena: Allocator, out: *std.ArrayList(Choice), v: Json, group: []const u8) Allocator.Error!void {
    const value = optString(v, "value") orelse return;
    try out.append(arena, .{ .value = value, .name = optString(v, "name") orelse value, .description = optString(v, "description") orelse "", .group = group });
}

fn modes(arena: Allocator, v: ?Json) Allocator.Error!?Option {
    const current = optString(v, "currentModeId") orelse return null;
    var out: std.ArrayList(Choice) = .empty;
    for (itemsOf(get(v, "availableModes"))) |i| {
        const id = optString(i, "id") orelse continue;
        try out.append(arena, .{ .value = id, .name = optString(i, "name") orelse id, .description = optString(i, "description") orelse "" });
    }
    return .{ .id = "mode", .name = "Mode", .category = .mode, .value = .{ .select = .{ .current = current, .choices = out.items } } };
}

fn itemsOf(v: ?Json) []const Json {
    return switch (v orelse return &.{}) {
        .array => |a| a.items,
        else => &.{},
    };
}

/// `list` copied, its strings too, in `a`.
pub fn copy(a: Allocator, list: []const Option) Allocator.Error![]Option {
    const out = try a.alloc(Option, list.len);
    for (list, out) |o, *c| {
        c.* = .{ .id = try a.dupe(u8, o.id), .name = try a.dupe(u8, o.name), .description = try a.dupe(u8, o.description), .category = o.category, .value = undefined };
        c.value = switch (o.value) {
            .boolean => o.value,
            .select => |s| .{ .select = .{ .current = try a.dupe(u8, s.current), .choices = try copyChoices(a, s.choices) } },
        };
    }
    return out;
}

fn copyChoices(a: Allocator, list: []const Choice) Allocator.Error![]const Choice {
    const out = try a.alloc(Choice, list.len);
    for (list, out) |x, *c| c.* = .{ .value = try a.dupe(u8, x.value), .name = try a.dupe(u8, x.name), .description = try a.dupe(u8, x.description), .group = try a.dupe(u8, x.group) };
    return out;
}

test {
    _ = @import("_test/options.zig");
}
