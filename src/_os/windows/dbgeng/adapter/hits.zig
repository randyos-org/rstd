//! A breakpoint's hit condition and message.

const std = @import("std");
const Adapter = @import("Adapter.zig");
const Language = @import("../Language.zig");

const Allocator = std.mem.Allocator;

/// Whether hit number `count` stops under the condition `text`: `5` is from
/// the fifth on, `== 5`, `> 5`, `>= 5`, `< 5`, `<= 5`, and `% 5` each fifth.
/// One that cannot be read always does.
pub fn stops(text: []const u8, count: u32) bool {
    const t = std.mem.trim(u8, text, " \t");
    if (t.len == 0) return true;
    const digits = std.mem.findAny(u8, t, "0123456789") orelse return true;
    const n = std.fmt.parseInt(u32, t[digits..], 10) catch return true;
    const operator = std.meta.stringToEnum(enum { @"==", @"=", @">", @">=", @"<", @"<=", @"%" }, std.mem.trim(u8, t[0..digits], " \t")) orelse return count >= n;
    return switch (operator) {
        .@"==", .@"=" => count == n,
        .@">" => count > n,
        .@">=" => count >= n,
        .@"<" => count < n,
        .@"<=" => count <= n,
        .@"%" => n != 0 and count % n == 0,
    };
}

test stops {
    try std.testing.expect(stops("", 1) and stops("3", 3) and stops("3", 4) and !stops("3", 2));
    try std.testing.expect(stops("== 2", 2) and !stops("==2", 3) and stops("% 3", 6) and !stops("%3", 7));
    try std.testing.expect(stops("> 1", 2) and !stops("<= 1", 2) and stops("what", 1));
}

/// The message `text` with each `{expression}` in it evaluated, in `a`.
pub fn message(s: *Adapter, a: Allocator, at: Language.At, text: []const u8) Adapter.Error![]const u8 {
    const e = s.engine orelse return text;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '{')) |open| {
        const close = std.mem.findScalarPos(u8, text, open, '}') orelse break;
        try out.appendSlice(a, text[i..open]);
        try out.appendSlice(a, switch (try s.options.language.evaluate(e, a, at, text[open + 1 .. close], .watch)) {
            .is => |v| v.text,
            .failed => |why| try a.print("<{s}>", .{why}),
        });
        i = close + 1;
    }
    try out.appendSlice(a, text[i..]);
    return out.items;
}
