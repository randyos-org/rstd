//! The answers that move about code: the places of a definition, a
//! declaration or the references to a name (`Location`, `LocationLink`),
//! the symbols of a document or a workspace, and the edits of a rename
//! (`WorkspaceEdit`), read from a response's result in an arena.

const std = @import("std");
const features = @import("features.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Range = types.Range;
const ReadError = types.ReadError;
const TextEdit = features.TextEdit;
const Value = std.json.Value;

/// A place in a document.
pub const Location = struct { uri: []const u8, range: Range };

/// The places of a `definition`, `declaration` or `references` result: a
/// location, an array of locations or of links (their target's selection),
/// or null for none.
pub fn locations(arena: Allocator, result: Value) ReadError![]const Location {
    return switch (result) {
        .null => &.{},
        .object => (try arena.dupe(Location, &.{try location(result)})),
        .array => |a| blk: {
            const out = try arena.alloc(Location, a.items.len);
            for (a.items, out) |v, *o| o.* = try location(v);
            break :blk out;
        },
        else => error.BadParams,
    };
}

fn location(v: Value) ReadError!Location {
    const o = try types.object(v);
    if (o.get("targetUri")) |uri| return .{
        .uri = try types.string(uri),
        .range = try types.range(o.get("targetSelectionRange") orelse o.get("targetRange") orelse return error.BadParams),
    };
    return .{ .uri = try types.string(o.get("uri") orelse return error.BadParams), .range = try types.range(o.get("range") orelse return error.BadParams) };
}

/// `SymbolKind`; a number the protocol does not name is kept.
pub const SymbolKind = enum(u8) {
    file = 1,
    module,
    namespace,
    package,
    class,
    method,
    property,
    field,
    constructor,
    @"enum",
    interface,
    function,
    variable,
    constant,
    string,
    number,
    boolean,
    array,
    object,
    key,
    null,
    enum_member,
    @"struct",
    event,
    operator,
    type_parameter,
    _,
};

/// A symbol: its name, its kind, where its name is, and how deep it is in
/// the symbols of its document (0 at the top). Of a workspace's symbols
/// and the flat symbols of a document, its document's URI and its
/// container's name.
pub const Symbol = struct {
    name: []const u8,
    detail: []const u8 = "",
    kind: ?SymbolKind = null,
    uri: []const u8 = "",
    range: Range,
    depth: u32 = 0,
    container: []const u8 = "",
};

/// The symbols of a `documentSymbol` or `workspace/symbol` result, in the
/// order of the text for `DocumentSymbol`s, which are flattened with their
/// depth; none for null. A `WorkspaceSymbol` without a range is at the
/// start of its document.
pub fn symbols(arena: Allocator, result: Value) ReadError![]const Symbol {
    if (result == .null) return &.{};
    var out: std.ArrayList(Symbol) = .empty;
    for (try types.array(result)) |v| try symbol(arena, &out, v, 0);
    return out.items;
}

fn symbol(arena: Allocator, out: *std.ArrayList(Symbol), v: Value, depth: u32) ReadError!void {
    const o = try types.object(v);
    var s: Symbol = .{
        .name = try types.string(o.get("name") orelse return error.BadParams),
        .kind = if (o.get("kind")) |k| @as(SymbolKind, @fromBackingInt(std.math.cast(u8, try types.number(k)) orelse 0)) else null,
        .depth = depth,
        .range = .{ .start = .{ .line = 0, .character = 0 }, .end = .{ .line = 0, .character = 0 } },
    };
    if (o.get("detail")) |d| s.detail = if (d == .string) d.string else "";
    if (o.get("containerName")) |c| s.container = if (c == .string) c.string else "";
    if (o.get("selectionRange")) |r| {
        s.range = try types.range(r);
    } else if (o.get("location")) |l| {
        const lo = try types.object(l);
        s.uri = try types.string(lo.get("uri") orelse return error.BadParams);
        if (lo.get("range")) |r| s.range = try types.range(r);
    } else if (o.get("range")) |r| s.range = try types.range(r);
    try out.append(arena, s);
    if (o.get("children")) |c| for (try types.array(c)) |child| try symbol(arena, out, child, depth + 1);
}

/// The edits of one document.
pub const FileEdits = struct { uri: []const u8, edits: []const TextEdit };

/// The edits of a `WorkspaceEdit` by document, from its `documentChanges`
/// where it has them, else its `changes`; its files created, renamed and
/// deleted are left out. None for null.
pub fn workspaceEdit(arena: Allocator, result: Value) ReadError![]const FileEdits {
    if (result == .null) return &.{};
    const o = try types.object(result);
    var out: std.ArrayList(FileEdits) = .empty;
    if (o.get("documentChanges")) |changes| {
        for (try types.array(changes)) |c| {
            const co = try types.object(c);
            const doc = types.object(co.get("textDocument") orelse continue) catch continue;
            try out.append(arena, .{ .uri = try types.string(doc.get("uri") orelse return error.BadParams), .edits = try edits(arena, co.get("edits") orelse return error.BadParams) });
        }
    } else if (o.get("changes")) |changes| {
        var it = (try types.object(changes)).iterator();
        while (it.next()) |e| try out.append(arena, .{ .uri = e.key_ptr.*, .edits = try edits(arena, e.value_ptr.*) });
    }
    return out.items;
}

fn edits(arena: Allocator, v: Value) ReadError![]const TextEdit {
    const list = try types.array(v);
    const out = try arena.alloc(TextEdit, list.len);
    for (list, out) |e, *o| o.* = try features.textEdit(e);
    return out;
}

test {
    _ = @import("_test/navigation.zig");
}
