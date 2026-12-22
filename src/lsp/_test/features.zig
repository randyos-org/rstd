//! Tests: completion lists, hover, signature help and capabilities read
//! from JSON, and snippets made plain.

const std = @import("std");
const features = @import("../features.zig");

const testing = std.testing;

fn json(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
}

test "lsp features: completion lists" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try features.completionList(a, try json(a,
        \\{"isIncomplete":true,"items":[
        \\ {"label":"print","kind":3,"detail":"fn print() void","documentation":{"kind":"markdown","value":"Prints."},
        \\  "sortText":"1","textEdit":{"range":{"start":{"line":0,"character":2},"end":{"line":0,"character":4}},"newText":"print()"}},
        \\ {"label":"x","kind":99,"filterText":"xx","insertText":"x$0","insertTextFormat":2,
        \\  "textEdit":{"insert":{"start":{"line":1,"character":0},"end":{"line":1,"character":1}},"replace":{"start":{"line":1,"character":0},"end":{"line":1,"character":3}},"newText":"x"},
        \\  "additionalTextEdits":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":0}},"newText":"use x;\n"}]},
        \\ {"label":"plain","documentation":"Plain text."}]}
    ));
    try testing.expect(list.incomplete);
    try testing.expectEqual(3, list.items.len);
    const p = list.items[0];
    try testing.expectEqual(features.CompletionKind.function, p.kind orelse return error.TestExpectedKind);
    try testing.expectEqualStrings("fn print() void", p.detail);
    try testing.expect((p.documentation orelse return error.TestExpectedDocs).markdown);
    try testing.expectEqualStrings("1", p.sort_text);
    try testing.expectEqualStrings("print", p.filter_text);
    const e = p.edit orelse return error.TestExpectedEdit;
    try testing.expectEqual(2, e.range.start.character);
    try testing.expectEqualStrings("print()", e.new_text);
    const x = list.items[1];
    try testing.expectEqual(99, @backingInt(x.kind orelse return error.TestExpectedKind));
    try testing.expect(x.snippet);
    try testing.expectEqualStrings("xx", x.filter_text);
    // an insert and replace edit gives its insert
    try testing.expectEqual(1, (x.edit orelse return error.TestExpectedEdit).range.end.character);
    try testing.expectEqual(1, x.additional_edits.len);
    const plain = list.items[2];
    try testing.expectEqualStrings("plain", plain.insert_text);
    try testing.expectEqualStrings("Plain text.", (plain.documentation orelse return error.TestExpectedDocs).value);

    // an array of items, and null
    const arr = try features.completionList(a, try json(a, "[{\"label\":\"a\"}]"));
    try testing.expect(!arr.incomplete);
    try testing.expectEqual(1, arr.items.len);
    try testing.expectEqual(0, (try features.completionList(a, .null)).items.len);
    try testing.expectError(error.BadParams, features.completionList(a, try json(a, "[{\"kind\":1}]")));
}

test "lsp features: hover" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const h = (try features.hover(a, try json(a,
        \\{"contents":{"kind":"plaintext","value":"const x: u8"},"range":{"start":{"line":3,"character":6},"end":{"line":3,"character":7}}}
    ))) orelse return error.TestExpectedHover;
    try testing.expectEqualStrings("const x: u8", h.contents.value);
    try testing.expect(!h.contents.markdown);
    try testing.expectEqual(3, (h.range orelse return error.TestExpectedRange).start.line);
    // marked strings, the code fenced in its language
    const m = (try features.hover(a, try json(a,
        \\{"contents":[{"language":"c","value":"int f(void)"},"Returns one."]}
    ))) orelse return error.TestExpectedHover;
    try testing.expect(m.contents.markdown);
    try testing.expectEqualStrings("```c\nint f(void)\n```\n\nReturns one.", m.contents.value);
    try testing.expect(try features.hover(a, .null) == null);
    try testing.expect(try features.hover(a, try json(a, "{\"contents\":\"  \"}")) == null);
}

test "lsp features: signature help" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const help = (try features.signatureHelp(a, try json(a,
        \\{"signatures":[
        \\ {"label":"f(a: u8, b: u8)","documentation":"Adds.","parameters":[{"label":"a: u8"},{"label":[9,14],"documentation":"The second."}]},
        \\ {"label":"g(\u00e9: u8, \u00e9: u8)","parameters":[{"label":"\u00e9: u8"},{"label":"\u00e9: u8"}],"activeParameter":0}],
        \\ "activeSignature":0,"activeParameter":1}
    ))) orelse return error.TestExpectedHelp;
    const act = help.active() orelse return error.TestExpectedSignature;
    try testing.expectEqual(1, act.parameter orelse return error.TestExpectedParameter);
    const f = act.signature;
    try testing.expectEqualStrings("a: u8", f.label[f.parameters[0].start..f.parameters[0].end]);
    try testing.expectEqualStrings("b: u8", f.label[f.parameters[1].start..f.parameters[1].end]);
    try testing.expectEqualStrings("The second.", (f.parameters[1].documentation orelse return error.TestExpectedDocs).value);
    // a label found twice is the next one; the signature's own active parameter wins
    const g = help.signatures[1];
    try testing.expectEqual(2, g.parameters[0].start);
    try testing.expect(g.parameters[1].start > g.parameters[0].start);
    const second: features.SignatureHelp = .{ .signatures = help.signatures, .active_signature = 1, .active_parameter = 1 };
    try testing.expectEqual(0, (second.active() orelse return error.TestExpectedSignature).parameter orelse return error.TestExpectedParameter);
    try testing.expect(try features.signatureHelp(a, .null) == null);
    try testing.expect(try features.signatureHelp(a, try json(a, "{\"signatures\":[]}")) == null);
}

test "lsp features: capabilities and snippets" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const caps = try json(a,
        \\{"hoverProvider":true,"definitionProvider":false,"referencesProvider":{},
        \\ "completionProvider":{"triggerCharacters":[".",":",""]},"signatureHelpProvider":{"triggerCharacters":["("]}}
    );
    try testing.expect(features.provides(caps, "hoverProvider"));
    try testing.expect(!features.provides(caps, "definitionProvider"));
    try testing.expect(features.provides(caps, "referencesProvider"));
    try testing.expect(!features.provides(caps, "renameProvider"));
    const t = try features.characters(a, caps, "completionProvider", "triggerCharacters");
    try testing.expectEqual(2, t.len);
    try testing.expectEqualStrings(":", t[1]);
    try testing.expectEqual(0, (try features.characters(a, caps, "signatureHelpProvider", "retriggerCharacters")).len);
    try testing.expectEqual(0, (try features.characters(a, .null, "completionProvider", "triggerCharacters")).len);

    try testing.expectEqualStrings("print(a, b)", try features.plainFromSnippet(a, "print(${1:a}, ${2:b})$0"));
    try testing.expectEqualStrings("f(x)", try features.plainFromSnippet(a, "f(${1:${2:x}})"));
    try testing.expectEqualStrings("one $ two", try features.plainFromSnippet(a, "${1|one,two|} \\$ two"));
}
