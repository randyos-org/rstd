//! Metadesk text from a tree, as the RAD Debugger writes its config: a
//! node whose children have no children of their own (but the last) has
//! them on its line after a colon; others get braces over lines of their
//! own; then the lines are indented by their depth.
//!
//! After `cfg_string_from_tree` (`src/config/config_core.c`), without its
//! schemas and paths, and `indented_from_string` (`src/base/base_strings.c`),
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools.

const std = @import("std");
const escape = @import("escape.zig");
const token = @import("token.zig");
const Node = @import("Node.zig");

const Allocator = std.mem.Allocator;

/// The text of `root`'s tree, whose strings are raw: they are escaped, and
/// quoted unless they read back as one label (`cfg_string_from_tree`).
pub fn text(gpa: Allocator, root: *Node) Allocator.Error![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var out: std.ArrayList(u8) = .empty;
    const Nest = struct { node: *Node, simple: bool };
    var nests: std.ArrayList(Nest) = .empty;
    var it: ?*Node = root;
    while (it) |c| {
        if (c.string.len != 0 or c.first == null) {
            const esc = try escape.escaped(a, c.string);
            const t = try token.tokenize(a, esc);
            const standalone = t.tokens.len == 1 and t.tokens[0].has(token.flag.label);
            if (nests.items.len > 0 and nests.items[nests.items.len - 1].simple) try out.append(a, ' ');
            if (standalone) {
                try out.appendSlice(a, esc);
            } else {
                try out.append(a, '"');
                try out.appendSlice(a, esc);
                try out.append(a, '"');
            }
        }
        const rec = c.recDepthFirstPre(root);
        if (c.first != null) {
            var simple = true;
            var ch = c.first;
            while (ch) |x| : (ch = x.next) if (x.first != null and x != c.last) {
                simple = false;
                break;
            };
            try nests.append(a, .{ .node = c, .simple = simple });
        }
        if (rec.push_count > 0) {
            if (nests.items[nests.items.len - 1].simple and c.string.len != 0) {
                try out.append(a, ':');
            } else {
                if (c.string.len != 0) try out.appendSlice(a, ":\n");
                try out.append(a, '{');
            }
        } else for (0..rec.pop_count) |_| {
            const n = nests.pop() orelse break;
            if (!n.simple) {
                try out.appendSlice(a, "\n}");
            } else if (n.node.string.len == 0) {
                try out.appendSlice(a, " }");
            }
        }
        if (nests.items.len == 0 or !nests.items[nests.items.len - 1].simple) try out.append(a, '\n');
        it = rec.next;
    }
    return indented(gpa, out.items);
}

/// `string`'s lines trimmed and indented two spaces for each brace,
/// bracket or parenthesis open before them, without empty lines at the
/// start (`indented_from_string`).
pub fn indented(gpa: Allocator, string: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var depth: usize = 0;
    var next_depth: usize = 0;
    var line_begin: usize = 0;
    for (0..string.len + 1) |i| {
        const b: u8 = if (i < string.len) string[i] else 0;
        switch (b) {
            '{', '[', '(' => next_depth += 1,
            '}', ']', ')' => {
                next_depth -|= 1;
                depth = next_depth;
            },
            '\n', 0 => {
                const line = std.mem.trim(u8, string[line_begin..i], " \t\r\n\x0b\x0c");
                if (line.len != 0) {
                    try out.appendNTimes(gpa, ' ', depth * 2);
                    try out.appendSlice(gpa, line);
                    try out.append(gpa, '\n');
                } else if (out.items.len != 0 and i < string.len) {
                    try out.append(gpa, '\n');
                }
                line_begin = i + 1;
                depth = next_depth;
            },
            else => {},
        }
    }
    return out.toOwnedSlice(gpa);
}
