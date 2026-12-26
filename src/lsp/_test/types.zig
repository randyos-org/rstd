//! Tests: UTF-16 columns, positions, diagnostics and sync kinds read from
//! JSON, and file URIs both ways.

const std = @import("std");
const sysinfo = @import("builtin");
const types = @import("../types.zig");

const testing = std.testing;

test "lsp types: UTF-16 lengths, columns and positions" {
    // e with an accent is one unit in two bytes; the emoji two units in four bytes
    const line = "a\u{e9}\u{1F600}b";
    try testing.expectEqual(@as(u32, 5), types.utf16Length(line));
    try testing.expectEqual(@as(usize, 0), types.byteColumn(line, 0));
    try testing.expectEqual(@as(usize, 3), types.byteColumn(line, 2));
    try testing.expectEqual(@as(usize, 7), types.byteColumn(line, 4));
    try testing.expectEqual(@as(usize, 8), types.byteColumn(line, 99));
    // a stray continuation byte counts as one
    try testing.expectEqual(@as(u32, 2), types.utf16Length("\x80a"));
    const text = "one\nt\u{e9}o\nthree";
    try testing.expectEqual(types.Position{ .line = 1, .character = 2 }, types.positionOf(text, 7));
    try testing.expectEqual(types.Position{ .line = 2, .character = 5 }, types.positionOf(text, text.len));
    // and back, past a line's end and the text's at most to their ends
    try testing.expectEqual(@as(usize, 7), types.offsetOf(text, .{ .line = 1, .character = 2 }));
    try testing.expectEqual(@as(usize, 8), types.offsetOf(text, .{ .line = 1, .character = 9 }));
    try testing.expectEqual(text.len, types.offsetOf(text, .{ .line = 7, .character = 0 }));
}

test "lsp types: diagnostics and the sync kind read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const params = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"uri":"file:///C:/p/a.zig","version":3,"diagnostics":[
        \\ {"range":{"start":{"line":1,"character":4},"end":{"line":1,"character":9}},"severity":1,"message":"bad","source":"zls"},
        \\ {"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"message":"no severity"}]}
    , .{});
    const p = try types.publishDiagnostics(a, params);
    try testing.expectEqualStrings("file:///C:/p/a.zig", p.uri);
    try testing.expectEqual(@as(?i64, 3), p.version);
    try testing.expectEqual(@as(usize, 2), p.diagnostics.len);
    try testing.expectEqual(@as(?types.Severity, .@"error"), p.diagnostics[0].severity);
    try testing.expectEqual(@as(u32, 4), p.diagnostics[0].range.start.character);
    try testing.expectEqualStrings("zls", p.diagnostics[0].source orelse "");
    try testing.expect(p.diagnostics[1].severity == null);
    const bad = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"uri\":1,\"diagnostics\":[]}", .{});
    try testing.expectError(error.BadParams, types.publishDiagnostics(a, bad));
    // written as the protocol's numbers
    const d: types.Diagnostic = .{ .range = p.diagnostics[0].range, .severity = .warning, .message = "m" };
    const json = try std.json.Stringify.valueAlloc(a, .{ .d = d, .kind = types.SyncKind.full }, .{ .emit_null_optional_fields = false });
    try testing.expect(std.mem.find(u8, json, "\"severity\":2") != null);
    try testing.expect(std.mem.find(u8, json, "\"kind\":1") != null);

    for ([_]struct { []const u8, types.SyncKind }{
        .{ "{\"capabilities\":{\"textDocumentSync\":2}}", .incremental },
        .{ "{\"capabilities\":{\"textDocumentSync\":{\"openClose\":true,\"change\":1}}}", .full },
        .{ "{\"capabilities\":{}}", .none },
        .{ "null", .none },
    }) |c| {
        const v = try std.json.parseFromSliceLeaky(std.json.Value, a, c[0], .{});
        try testing.expectEqual(c[1], types.syncKind(v));
    }
}

test "lsp types: a diagnostic's code and related places, read and written back" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const params = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"uri":"file:///C:/p/a.c","diagnostics":[
        \\ {"range":{"start":{"line":1,"character":4},"end":{"line":1,"character":9}},"code":"typecheck_call","message":"bad",
        \\  "relatedInformation":[{"location":{"uri":"file:///C:/p/a.h","range":{"start":{"line":5,"character":4},"end":{"line":5,"character":9}}},"message":"declared here"}]},
        \\ {"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"code":7,"message":"m"}]}
    , .{});
    const p = try types.publishDiagnostics(a, params);
    try testing.expectEqualStrings("typecheck_call", (p.diagnostics[0].code orelse return error.TestExpectedCode).string);
    const places = p.diagnostics[0].relatedInformation orelse return error.TestExpectedPlaces;
    try testing.expectEqualStrings("declared here", places[0].message);
    try testing.expectEqual(@as(u32, 5), places[0].location.range.start.line);
    const json = try std.json.Stringify.valueAlloc(a, p.diagnostics, .{ .emit_null_optional_fields = false });
    const back = try types.publishDiagnostics(a, try std.json.parseFromSliceLeaky(std.json.Value, a, try a.print("{{\"uri\":\"u\",\"diagnostics\":{s}}}", .{json}), .{}));
    try testing.expectEqualDeep(p.diagnostics, back.diagnostics);
}

test "lsp types: whether a server is told of saves" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_]struct { []const u8, types.SaveKind }{
        .{ "{\"capabilities\":{\"textDocumentSync\":2}}", .saved },
        .{ "{\"capabilities\":{\"textDocumentSync\":{\"change\":2}}}", .none },
        .{ "{\"capabilities\":{\"textDocumentSync\":{\"save\":true}}}", .saved },
        .{ "{\"capabilities\":{\"textDocumentSync\":{\"save\":{}}}}", .saved },
        .{ "{\"capabilities\":{\"textDocumentSync\":{\"save\":{\"includeText\":true}}}}", .with_text },
        .{ "null", .none },
    }) |c| try testing.expectEqual(c[1], types.saveKind(try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), c[0], .{})));
}

test "lsp types: file URIs both ways" {
    const gpa = testing.allocator;
    const uri = try types.fileUri(gpa, "C:\\My Files\\a+b.zig");
    defer gpa.free(uri);
    try testing.expectEqualStrings("file:///C:/My%20Files/a%2Bb.zig", uri);
    const back = (try types.pathFromUri(gpa, uri)) orelse return error.TestExpectedPath;
    defer gpa.free(back);
    const want = if (sysinfo.os.tag == .windows) "C:\\My Files\\a+b.zig" else "C:/My Files/a+b.zig";
    try testing.expectEqualStrings(want, back);
    const unix = try types.fileUri(gpa, "/home/x/y.c");
    defer gpa.free(unix);
    try testing.expectEqualStrings("file:///home/x/y.c", unix);
    // VS Code's form, the colon encoded
    const vscode = (try types.pathFromUri(gpa, "file:///c%3A/p/q.zig")) orelse return error.TestExpectedPath;
    defer gpa.free(vscode);
    try testing.expectEqualStrings(if (sysinfo.os.tag == .windows) "C:\\p\\q.zig" else "C:/p/q.zig", vscode);
    try testing.expect(try types.pathFromUri(gpa, "untitled:1") == null);
    try testing.expect(try types.pathFromUri(gpa, "file:///a%2") == null);
}
