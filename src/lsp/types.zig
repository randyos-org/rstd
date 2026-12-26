//! The Language Server Protocol's types a client keeps a document in step
//! with and reads diagnostics by: positions, whose characters count UTF-16
//! code units, as the protocol's default encoding does; ranges; the
//! change of a document's text; diagnostics; and `file:` URIs.

const std = @import("std");
const sysinfo = @import("builtin");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// A 0-based line, and a character in it in UTF-16 code units.
pub const Position = struct { line: u32, character: u32 };

pub const Range = struct { start: Position, end: Position };

/// `TextDocumentContentChangeEvent`: `range` replaced by `text`, or the
/// whole text when there is no range.
pub const ContentChange = struct {
    range: ?Range = null,
    text: []const u8,
};

/// How a server wants a document's changes (`TextDocumentSyncKind`).
pub const SyncKind = enum(u2) {
    none = 0,
    full = 1,
    incremental = 2,

    /// Written as the protocol's number, not its name.
    pub fn jsonStringify(self: @This(), jw: anytype) !void {
        try jw.write(@backingInt(self));
    }
};

pub const Severity = enum(u3) {
    @"error" = 1,
    warning = 2,
    information = 3,
    hint = 4,

    /// Written as the protocol's number, not its name.
    pub fn jsonStringify(self: @This(), jw: anytype) !void {
        try jw.write(@backingInt(self));
    }
};

/// A diagnostic's code: the check or the error it is of.
pub const Code = union(enum) {
    number: i64,
    string: []const u8,

    pub fn jsonStringify(self: Code, jw: anytype) !void {
        switch (self) {
            .number => |n| try jw.write(n),
            .string => |s| try jw.write(s),
        }
    }
};

/// A place that explains a diagnostic. The fields have the protocol's
/// names, as a diagnostic is sent back when its actions are asked for.
pub const Related = struct {
    location: struct { uri: []const u8, range: Range },
    message: []const u8,
};

pub const Diagnostic = struct {
    range: Range,
    /// Null when the server leaves it to the client.
    severity: ?Severity = null,
    message: []const u8,
    source: ?[]const u8 = null,
    code: ?Code = null,
    relatedInformation: ?[]const Related = null,
};

/// The parameters of `textDocument/publishDiagnostics`.
pub const PublishDiagnostics = struct {
    uri: []const u8,
    version: ?i64 = null,
    diagnostics: []const Diagnostic,
};

pub const ReadError = Allocator.Error || error{
    /// A value is missing or of another type than the protocol's.
    BadParams,
};

/// The parameters of `textDocument/publishDiagnostics` from `params`, in
/// `arena`; what the protocol does not require may be missing.
pub fn publishDiagnostics(arena: Allocator, params: Value) ReadError!PublishDiagnostics {
    const obj = try object(params);
    const list = switch (obj.get("diagnostics") orelse return error.BadParams) {
        .array => |a| a.items,
        else => return error.BadParams,
    };
    const out = try arena.alloc(Diagnostic, list.len);
    for (list, out) |v, *d| {
        const o = try object(v);
        d.* = .{
            .range = try range(o.get("range") orelse return error.BadParams),
            .message = try string(o.get("message") orelse return error.BadParams),
            .severity = if (o.get("severity")) |s| switch (s) {
                .integer => |n| std.enums.fromInt(Severity, n),
                else => null,
            } else null,
            .source = optString(v, "source"),
            .code = if (o.get("code")) |c| switch (c) {
                .integer => |n| .{ .number = n },
                .string => |t| .{ .string = t },
                else => null,
            } else null,
            .relatedInformation = if (get(v, "relatedInformation")) |r| try related(arena, r) else null,
        };
    }
    return .{
        .uri = try string(obj.get("uri") orelse return error.BadParams),
        .version = if (obj.get("version")) |v| switch (v) {
            .integer => |n| n,
            else => null,
        } else null,
        .diagnostics = out,
    };
}

fn related(arena: Allocator, v: Value) ReadError![]const Related {
    const list = try array(v);
    const out = try arena.alloc(Related, list.len);
    for (list, out) |r, *o| {
        const at = get(r, "location") orelse return error.BadParams;
        o.* = .{
            .location = .{ .uri = try reqString(at, "uri"), .range = try range(get(at, "range") orelse return error.BadParams) },
            .message = try reqString(r, "message"),
        };
    }
    return out;
}

/// What a server wants told of a document's save.
pub const SaveKind = enum { none, saved, with_text };

/// Whether a server's `InitializeResult` asks for `textDocument/didSave`:
/// its `textDocumentSync.save`, a boolean or an object with `includeText`.
/// A server that gives a kind alone for its `textDocumentSync` is told, as
/// the protocol has it.
pub fn saveKind(result: Value) SaveKind {
    const s = get(get(result, "capabilities"), "textDocumentSync") orelse return .none;
    if (s == .integer) return if (s.integer == 0) .none else .saved;
    return switch (get(s, "save") orelse return .none) {
        .bool => |b| if (b) .saved else .none,
        .object => |o| if (o.get("includeText")) |t| (if (t == .bool and t.bool) .with_text else .saved) else .saved,
        else => .none,
    };
}

/// How a server's `InitializeResult` asks for changes: its
/// `capabilities.textDocumentSync`, a kind or an object with a `change`.
pub fn syncKind(result: Value) SyncKind {
    const caps = (object(result) catch return .none).get("capabilities") orelse return .none;
    const sync = (object(caps) catch return .none).get("textDocumentSync") orelse return .none;
    const kind = switch (sync) {
        .integer => |n| n,
        .object => |o| if (o.get("change")) |c| switch (c) {
            .integer => |n| n,
            else => 0,
        } else 0,
        else => 0,
    };
    return std.enums.fromInt(SyncKind, kind) orelse .none;
}

/// The object `v` is.
pub fn object(v: Value) ReadError!std.json.ObjectMap {
    return switch (v) {
        .object => |o| o,
        else => error.BadParams,
    };
}

/// The items of the array `v` is.
pub fn array(v: Value) ReadError![]const Value {
    return switch (v) {
        .array => |a| a.items,
        else => error.BadParams,
    };
}

/// The string `v` is.
pub fn string(v: Value) ReadError![]const u8 {
    return switch (v) {
        .string => |s| s,
        else => error.BadParams,
    };
}

/// The `u32` `v` is.
pub fn number(v: Value) ReadError!u32 {
    return switch (v) {
        .integer => |n| std.math.cast(u32, n) orelse error.BadParams,
        else => error.BadParams,
    };
}

/// The member `name` of the object `v`; null where `v` is no object or
/// has no such member, or it is null.
pub fn get(v: ?Value, name: []const u8) ?Value {
    const o = v orelse return null;
    const m = switch (o) {
        .object => |m| m,
        else => return null,
    };
    const got = m.get(name) orelse return null;
    return if (got == .null) null else got;
}

/// The string member `name` of `v`, or null.
pub fn optString(v: ?Value, name: []const u8) ?[]const u8 {
    const s = get(v, name) orelse return null;
    return if (s == .string) s.string else null;
}

/// The string member `name` of `v`.
pub fn reqString(v: ?Value, name: []const u8) ReadError![]const u8 {
    return optString(v, name) orelse error.BadParams;
}

/// The enumeration `E`'s value named by the string member `name` of `v`;
/// `default` where it is missing or not known.
pub fn enumOf(comptime E: type, v: ?Value, name: []const u8, default: E) E {
    const s = optString(v, name) orelse return default;
    return std.meta.stringToEnum(E, s) orelse default;
}

/// The `Position` `v` holds.
pub fn position(v: Value) ReadError!Position {
    const o = try object(v);
    return .{ .line = try number(o.get("line") orelse return error.BadParams), .character = try number(o.get("character") orelse return error.BadParams) };
}

/// The `Range` `v` holds.
pub fn range(v: Value) ReadError!Range {
    const o = try object(v);
    return .{ .start = try position(o.get("start") orelse return error.BadParams), .end = try position(o.get("end") orelse return error.BadParams) };
}

/// The UTF-16 code units of the UTF-8 `bytes`; a byte that begins no
/// character counts as one, as U+FFFD would.
pub fn utf16Length(bytes: []const u8) u32 {
    var n: u32 = 0;
    var i: usize = 0;
    while (i < bytes.len) {
        const len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
        n += if (len == 4 and i + 4 <= bytes.len) 2 else 1;
        i += if (i + len <= bytes.len) len else 1;
    }
    return n;
}

/// The bytes of `line` before UTF-16 code unit `character`, at most all of
/// them; a character's units all count it.
pub fn byteColumn(line: []const u8, character: u32) usize {
    var units: u32 = 0;
    var i: usize = 0;
    while (i < line.len and units < character) {
        const len = std.unicode.utf8ByteSequenceLength(line[i]) catch 1;
        units += if (len == 4 and i + 4 <= line.len) 2 else 1;
        i += if (i + len <= line.len) len else 1;
    }
    return i;
}

/// The position of byte `offset` of `text`.
pub fn positionOf(text: []const u8, offset: usize) Position {
    const before = text[0..@min(offset, text.len)];
    const line_start = if (std.mem.findScalarLast(u8, before, '\n')) |i| i + 1 else 0;
    return .{
        .line = @intCast(std.mem.countScalar(u8, before, '\n')),
        .character = utf16Length(before[line_start..]),
    };
}

/// The byte offset of `p` in `text`, at most its end: `positionOf` undone.
pub fn offsetOf(text: []const u8, p: Position) usize {
    var line: u32 = 0;
    var start: usize = 0;
    while (line < p.line) : (line += 1) start = (std.mem.findScalarPos(u8, text, start, '\n') orelse return text.len) + 1;
    const end = std.mem.findScalarPos(u8, text, start, '\n') orelse text.len;
    return start + byteColumn(text[start..end], p.character);
}

/// The `file:` URI of the absolute path `path`, in `gpa`: separators as
/// `/`, a Windows drive given a `/` before it, and every byte but the
/// unreserved ones and `/` percent-encoded, the drive's colon kept.
pub fn fileUri(gpa: Allocator, path: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "file://");
    const drive = path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':';
    if (drive) {
        try out.append(gpa, '/');
        try out.appendSlice(gpa, path[0..2]);
    }
    for (path[if (drive) 2 else 0..]) |c| {
        if (c == '\\' or c == '/') {
            try out.append(gpa, '/');
        } else if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            try out.append(gpa, c);
        } else try out.print(gpa, "%{X:0>2}", .{c});
    }
    return out.toOwnedSlice(gpa);
}

/// The path of a `file:` URI, in `gpa`, with the system's separators;
/// null for another scheme or a bad escape.
pub fn pathFromUri(gpa: Allocator, uri: []const u8) Allocator.Error!?[]u8 {
    const prefix = "file://";
    if (uri.len < prefix.len or !std.ascii.eqlIgnoreCase(uri[0..prefix.len], prefix)) return null;
    var rest = uri[prefix.len..];
    // a host before the path is not read
    const slash = std.mem.findScalar(u8, rest, '/') orelse return null;
    rest = rest[slash..];
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        var c = rest[i];
        if (c == '%') {
            if (i + 2 >= rest.len) {
                out.deinit(gpa);
                return null;
            }
            c = std.fmt.parseInt(u8, rest[i + 1 .. i + 3], 16) catch {
                out.deinit(gpa);
                return null;
            };
            i += 2;
        }
        try out.append(gpa, c);
    }
    var path = out.items;
    // `/C:/x` is `C:/x`, the drive in upper case, as Windows shows it
    if (path.len >= 3 and path[0] == '/' and std.ascii.isAlphabetic(path[1]) and path[2] == ':') {
        std.mem.copyForwards(u8, path[0 .. path.len - 1], path[1..]);
        out.shrinkRetainingCapacity(path.len - 1);
        path = out.items;
        path[0] = std.ascii.toUpper(path[0]);
    }
    if (sysinfo.os.tag == .windows) std.mem.replaceScalar(u8, path, '/', '\\');
    return try out.toOwnedSlice(gpa);
}

test {
    _ = @import("_test/types.zig");
}
