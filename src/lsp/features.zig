//! The nswers of a server's language features that an editor shows:
//! completion items, signature help and hover, read from the result of a
//! response (a `std.json.Value`) in an arena; and what a server's
//! capabilities say of them.

const std = @import("std");
const types = @import("types.zig");
const values = @import("../jsonrpc/__root__.zig").values;

const Allocator = std.mem.Allocator;
const Range = types.Range;
const ReadError = values.ReadError;
const array = values.array;
const Value = std.json.Value;

/// Text for a person, plain or in Markdown: a `MarkupContent`, a string,
/// or the older `MarkedString`, whose code is put in a fence of its language.
pub const Markup = struct {
    markdown: bool = false,
    value: []const u8,
};

pub const TextEdit = struct { range: Range, new_text: []const u8 };

/// `CompletionItemKind`; a number the protocol does not name is kept.
pub const CompletionKind = enum(u8) {
    text = 1,
    method,
    function,
    constructor,
    field,
    variable,
    class,
    interface,
    module,
    property,
    unit,
    value,
    @"enum",
    keyword,
    snippet,
    color,
    file,
    reference,
    folder,
    enum_member,
    constant,
    @"struct",
    event,
    operator,
    type_parameter,
    _,
};

pub const CompletionItem = struct {
    label: []const u8,
    kind: ?CompletionKind = null,
    detail: []const u8 = "",
    documentation: ?Markup = null,
    /// What the items are sorted and filtered by: the label where missing.
    sort_text: []const u8,
    filter_text: []const u8,
    /// What choosing it puts in, over the word before the cursor where it
    /// has no `edit`: the label where missing.
    insert_text: []const u8,
    /// `insert_text` and `edit` are snippets (`plainFromSnippet`).
    snippet: bool = false,
    /// The edit choosing it makes; of an `InsertReplaceEdit`, its insert.
    edit: ?TextEdit = null,
    additional_edits: []const TextEdit = &.{},
};

pub const CompletionList = struct {
    /// The list changes as more is typed: asked for again, not filtered.
    incomplete: bool = false,
    items: []const CompletionItem = &.{},
};

/// The completion items of a `textDocument/completion` result: a list, an
/// array of items, or null for none.
pub fn completionList(arena: Allocator, result: Value) ReadError!CompletionList {
    const list: []const Value, const incomplete = switch (result) {
        .null => return .{},
        .array => |a| .{ a.items, false },
        .object => |o| .{ try array(o.get("items") orelse return error.BadParams), boolean(o.get("isIncomplete")) },
        else => return error.BadParams,
    };
    const items = try arena.alloc(CompletionItem, list.len);
    for (list, items) |v, *it| it.* = try completionItem(arena, v);
    return .{ .incomplete = incomplete, .items = items };
}

fn completionItem(arena: Allocator, v: Value) ReadError!CompletionItem {
    const o = try values.object(v);
    const label = try values.string(o.get("label") orelse return error.BadParams);
    var item: CompletionItem = .{
        .label = label,
        .detail = optString(o.get("detail")) orelse "",
        .sort_text = optString(o.get("sortText")) orelse label,
        .filter_text = optString(o.get("filterText")) orelse label,
        .insert_text = optString(o.get("insertText")) orelse label,
        .snippet = if (o.get("insertTextFormat")) |f| f == .integer and f.integer == 2 else false,
    };
    if (o.get("kind")) |k| if (k == .integer) if (std.math.cast(u8, k.integer)) |n| {
        item.kind = @as(CompletionKind, @fromBackingInt(n));
    };
    if (o.get("documentation")) |d| item.documentation = try markup(arena, d);
    if (o.get("textEdit")) |e| item.edit = try textEdit(e);
    if (o.get("additionalTextEdits")) |l| {
        const edits = try array(l);
        const out = try arena.alloc(TextEdit, edits.len);
        for (edits, out) |e, *t| t.* = try textEdit(e);
        item.additional_edits = out;
    }
    return item;
}

/// The edits of a `TextEdit[]`, as `textDocument/formatting` answers; none
/// for null.
pub fn textEdits(arena: Allocator, v: Value) ReadError![]const TextEdit {
    if (v == .null) return &.{};
    const list = try array(v);
    const out = try arena.alloc(TextEdit, list.len);
    for (list, out) |e, *o| o.* = try textEdit(e);
    return out;
}

/// A `TextEdit`, or the insert of an `InsertReplaceEdit`.
pub fn textEdit(v: Value) ReadError!TextEdit {
    const o = try values.object(v);
    const r = o.get("range") orelse o.get("insert") orelse return error.BadParams;
    return .{ .range = try types.range(r), .new_text = try values.string(o.get("newText") orelse return error.BadParams) };
}

/// The text of `v`, a `MarkupContent`, a `MarkedString` or an array of
/// them, in `arena`; the parts of an array are put one after another.
pub fn markup(arena: Allocator, v: Value) ReadError!Markup {
    switch (v) {
        .string => |s| return .{ .value = s },
        .object => |o| {
            const value = try values.string(o.get("value") orelse return error.BadParams);
            if (o.get("language")) |lang| return .{ .markdown = true, .value = try arena.print("```{s}\n{s}\n```", .{ try values.string(lang), value }) };
            const kind = optString(o.get("kind")) orelse "plaintext";
            return .{ .markdown = std.mem.eql(u8, kind, "markdown"), .value = value };
        },
        .array => |a| {
            var out: std.ArrayList(u8) = .empty;
            var md = false;
            for (a.items, 0..) |part, i| {
                const m = try markup(arena, part);
                md = md or m.markdown;
                if (i != 0) try out.appendSlice(arena, "\n\n");
                try out.appendSlice(arena, m.value);
            }
            return .{ .markdown = md, .value = out.items };
        },
        else => return error.BadParams,
    }
}

pub const Hover = struct {
    contents: Markup,
    range: ?Range = null,
};

/// The hover of a `textDocument/hover` result; null for none, or for
/// empty contents.
pub fn hover(arena: Allocator, result: Value) ReadError!?Hover {
    if (result == .null) return null;
    const o = try values.object(result);
    const contents = try markup(arena, o.get("contents") orelse return error.BadParams);
    if (std.mem.trim(u8, contents.value, " \t\r\n").len == 0) return null;
    return .{ .contents = contents, .range = if (o.get("range")) |r| try types.range(r) else null };
}

pub const Parameter = struct {
    /// Its part of the signature's label, in bytes; empty where the label
    /// does not hold it.
    start: usize = 0,
    end: usize = 0,
    documentation: ?Markup = null,
};

pub const Signature = struct {
    label: []const u8,
    documentation: ?Markup = null,
    parameters: []const Parameter = &.{},
    /// Which parameter the cursor is in, where the signature says.
    active_parameter: ?u32 = null,
};

pub const SignatureHelp = struct {
    signatures: []const Signature,
    active_signature: u32 = 0,
    active_parameter: ?u32 = null,

    /// The signature shown, and the parameter the cursor is in; the
    /// signature's own active parameter wins over the help's.
    pub fn active(self: SignatureHelp) ?struct { signature: Signature, parameter: ?u32 } {
        if (self.signatures.len == 0) return null;
        const s = self.signatures[@min(self.active_signature, self.signatures.len - 1)];
        return .{ .signature = s, .parameter = s.active_parameter orelse self.active_parameter };
    }
};

/// The signature help of a `textDocument/signatureHelp` result; null for
/// none, or for no signatures.
pub fn signatureHelp(arena: Allocator, result: Value) ReadError!?SignatureHelp {
    if (result == .null) return null;
    const o = try values.object(result);
    const list = try array(o.get("signatures") orelse return error.BadParams);
    if (list.len == 0) return null;
    const sigs = try arena.alloc(Signature, list.len);
    for (list, sigs) |v, *s| s.* = try signature(arena, v);
    return .{
        .signatures = sigs,
        .active_signature = optNumber(o.get("activeSignature")) orelse 0,
        .active_parameter = optNumber(o.get("activeParameter")),
    };
}

fn signature(arena: Allocator, v: Value) ReadError!Signature {
    const o = try values.object(v);
    const label = try values.string(o.get("label") orelse return error.BadParams);
    var s: Signature = .{ .label = label, .active_parameter = optNumber(o.get("activeParameter")) };
    if (o.get("documentation")) |d| s.documentation = try markup(arena, d);
    if (o.get("parameters")) |l| {
        const params = try array(l);
        const out = try arena.alloc(Parameter, params.len);
        var from: usize = 0;
        for (params, out) |p, *param| {
            param.* = try parameter(arena, label, from, p);
            if (param.end > param.start) from = param.end;
        }
        s.parameters = out;
    }
    return s;
}

/// A parameter of the signature `label`, whose label is a string found in
/// it from byte `from` on, or a range of it in UTF-16 code units.
fn parameter(arena: Allocator, label: []const u8, from: usize, v: Value) ReadError!Parameter {
    const o = try values.object(v);
    var p: Parameter = .{};
    if (o.get("documentation")) |d| p.documentation = try markup(arena, d);
    switch (o.get("label") orelse return error.BadParams) {
        .string => |s| if (std.mem.findPos(u8, label, from, s)) |at| {
            p.start = at;
            p.end = at + s.len;
        },
        .array => |a| {
            if (a.items.len != 2) return error.BadParams;
            p.start = types.byteColumn(label, try values.number(a.items[0]));
            p.end = @max(p.start, types.byteColumn(label, try values.number(a.items[1])));
        },
        else => return error.BadParams,
    }
    return p;
}

/// Whether a server's capabilities (`InitializeResult.capabilities`) offer
/// `provider` (`hoverProvider`, `definitionProvider`): true, or options.
pub fn provides(capabilities: Value, provider: []const u8) bool {
    const caps = values.object(capabilities) catch return false;
    return switch (caps.get(provider) orelse return false) {
        .bool => |b| b,
        .object => true,
        else => false,
    };
}

/// The characters of the options of `provider` named `field`
/// (`completionProvider`'s `triggerCharacters`, `signatureHelpProvider`'s
/// `retriggerCharacters`); none where they are missing.
pub fn characters(arena: Allocator, capabilities: Value, provider: []const u8, field: []const u8) Allocator.Error![]const []const u8 {
    const caps = values.object(capabilities) catch return &.{};
    const options = values.object(caps.get(provider) orelse return &.{}) catch return &.{};
    const list = array(options.get(field) orelse return &.{}) catch return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |c| if (c == .string and c.string.len != 0) try out.append(arena, c.string);
    return out.items;
}

/// The text of the snippet `snippet`, in `arena`: each tab stop gone, each
/// placeholder its text, each choice its first, and escapes undone.
pub fn plainFromSnippet(arena: Allocator, snippet: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < snippet.len) {
        const c = snippet[i];
        if (c == '\\' and i + 1 < snippet.len) {
            try out.append(arena, snippet[i + 1]);
            i += 2;
        } else if (c == '$' and i + 1 < snippet.len and std.ascii.isDigit(snippet[i + 1])) {
            i += 1;
            while (i < snippet.len and std.ascii.isDigit(snippet[i])) i += 1;
        } else if (c == '$' and i + 1 < snippet.len and snippet[i + 1] == '{') {
            i += 2;
            while (i < snippet.len and std.ascii.isDigit(snippet[i])) i += 1;
            if (i < snippet.len and (snippet[i] == ':' or snippet[i] == '|')) {
                const choice = snippet[i] == '|';
                i += 1;
                // nested placeholders are read as their text
                const inner_start = i;
                var depth: usize = 0;
                while (i < snippet.len and !(depth == 0 and snippet[i] == '}')) : (i += 1) {
                    if (snippet[i] == '{') depth += 1;
                    if (snippet[i] == '}') depth -= 1;
                }
                var inner = snippet[inner_start..i];
                if (choice) inner = inner[0 .. std.mem.findAny(u8, inner, ",|") orelse inner.len];
                try out.appendSlice(arena, try plainFromSnippet(arena, inner));
            }
            if (i < snippet.len) i += 1;
        } else {
            try out.append(arena, c);
            i += 1;
        }
    }
    return out.items;
}

fn boolean(v: ?Value) bool {
    const b = v orelse return false;
    return b == .bool and b.bool;
}

fn optString(v: ?Value) ?[]const u8 {
    const s = v orelse return null;
    return if (s == .string) s.string else null;
}

fn optNumber(v: ?Value) ?u32 {
    const n = v orelse return null;
    return if (n == .integer) std.math.cast(u32, n.integer) else null;
}

test {
    _ = @import("_test/features.zig");
}
