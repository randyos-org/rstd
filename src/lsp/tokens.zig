//! Semantic tokens: what a server says each name of a document is, read
//! from the answer to `textDocument/semanticTokens/full` (its numbers, five
//! to a token, each place relative to the token before) with the legend of
//! the server's capabilities, and placed as bytes of the text it was given.

const std = @import("std");
const types = @import("types.zig");
const values = @import("../jsonrpc/__root__.zig").values;

const Allocator = std.mem.Allocator;
const ReadError = values.ReadError;
const Value = std.json.Value;

/// The protocol's token types and modifiers, which a client says it knows.
pub const standard_types = [_][]const u8{
    "namespace", "type",     "class",      "enum",   "interface", "struct",   "typeParameter", "parameter",
    "variable",  "property", "enumMember", "event",  "function",  "method",   "macro",         "keyword",
    "modifier",  "comment",  "string",     "number", "regexp",    "operator", "decorator",     "label",
};
pub const standard_modifiers = [_][]const u8{
    "declaration", "definition", "readonly", "static", "deprecated", "abstract", "async", "modification", "documentation", "defaultLibrary",
};

/// The names of a server's token types and modifiers, which its tokens
/// give by index and by bit.
pub const Legend = struct {
    types: []const []const u8 = &.{},
    modifiers: []const []const u8 = &.{},

    /// The name of type `index`, or "" for one the legend does not have.
    pub fn typeName(self: Legend, index: u32) []const u8 {
        return if (index < self.types.len) self.types[index] else "";
    }

    /// Whether `modifiers` has the modifier named `name`.
    pub fn has(self: Legend, modifiers: u32, name: []const u8) bool {
        for (self.modifiers, 0..) |m, i| {
            if (i < 32 and modifiers & (@as(u32, 1) << @intCast(i)) != 0 and std.mem.eql(u8, m, name)) return true;
        }
        return false;
    }
};

/// The legend of a server's capabilities (`InitializeResult.capabilities`),
/// where it gives the tokens of whole documents; null where it does not.
pub fn legend(arena: Allocator, capabilities: Value) Allocator.Error!?Legend {
    const caps = values.object(capabilities) catch return null;
    const options = values.object(caps.get("semanticTokensProvider") orelse return null) catch return null;
    const full = options.get("full") orelse return null;
    if (!(full == .object or (full == .bool and full.bool))) return null;
    const l = values.object(options.get("legend") orelse return null) catch return null;
    return .{ .types = try names(arena, l.get("tokenTypes")), .modifiers = try names(arena, l.get("tokenModifiers")) };
}

fn names(arena: Allocator, v: ?Value) Allocator.Error![]const []const u8 {
    const list = values.array(v orelse return &.{}) catch return &.{};
    const out = try arena.alloc([]const u8, list.len);
    for (list, out) |n, *o| o.* = if (n == .string) n.string else "";
    return out;
}

/// A token: its place in lines and UTF-16 code units, its type's index in
/// the legend and its modifiers' bits.
pub const Token = struct { line: u32, start: u32, length: u32, type: u32, modifiers: u32 };

/// The tokens of a `SemanticTokens` result, in `arena`; none for null.
pub fn decode(arena: Allocator, result: Value) ReadError![]const Token {
    if (result == .null) return &.{};
    const o = try values.object(result);
    const data = try values.array(o.get("data") orelse return error.BadParams);
    if (data.len % 5 != 0) return error.BadParams;
    const out = try arena.alloc(Token, data.len / 5);
    var line: u32 = 0;
    var start: u32 = 0;
    for (out, 0..) |*t, i| {
        const d = data[i * 5 ..][0..5];
        const delta_line = try values.number(d[0]);
        const delta_start = try values.number(d[1]);
        line = std.math.add(u32, line, delta_line) catch return error.BadParams;
        start = if (delta_line == 0) std.math.add(u32, start, delta_start) catch return error.BadParams else delta_start;
        t.* = .{ .line = line, .start = start, .length = try values.number(d[2]), .type = try values.number(d[3]), .modifiers = try values.number(d[4]) };
    }
    return out;
}

/// A token as bytes of the text.
pub const Placed = struct { min: usize, max: usize, type: u32, modifiers: u32 };

/// `tokens` as bytes of `text`, the text the server was given, in
/// `arena`; one past a line's end is cut at it, and one out of order or
/// past the text is left out.
pub fn place(arena: Allocator, text: []const u8, tokens: []const Token) Allocator.Error![]const Placed {
    var out: std.ArrayList(Placed) = .empty;
    try out.ensureTotalCapacity(arena, tokens.len);
    var line: u32 = 0;
    var line_start: usize = 0;
    var end_before: usize = 0;
    for (tokens) |t| {
        if (t.line < line) continue;
        while (line < t.line) : (line += 1) {
            line_start = (std.mem.findScalarPos(u8, text, line_start, '\n') orelse return out.items) + 1;
        }
        const line_end = std.mem.findScalarPos(u8, text, line_start, '\n') orelse text.len;
        const line_text = std.mem.trimEnd(u8, text[line_start..line_end], "\r");
        const a = line_start + types.byteColumn(line_text, t.start);
        const b = a + types.byteColumn(text[a .. line_start + line_text.len], t.length);
        if (a < end_before or b <= a) continue;
        out.appendAssumeCapacity(.{ .min = a, .max = b, .type = t.type, .modifiers = t.modifiers });
        end_before = b;
    }
    return out.items;
}

test {
    _ = @import("_test/tokens.zig");
}
