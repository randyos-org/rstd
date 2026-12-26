//! Metadesk's tree from its tokens: a node for each label, its children
//! after a colon, in braces, brackets or parentheses or up to the end of
//! the line, and its tags (`@name`, with children of their own in
//! delimiters).
//!
//! After `md_parse_from_text_tokens` and `md_parse_from_text`
//! (`src/mdesk/mdesk.c`), commit d33d0a49 of EpicGames/raddebugger; MIT,
//! Copyright (c) Epic Games Tools.

const std = @import("std");
const token = @import("token.zig");
const Msg = @import("Msg.zig");
const Node = @import("Node.zig");

const Allocator = std.mem.Allocator;
const Token = token.Token;
const tf = token.flag;
const nf = Node.flag;

pub const Result = struct { root: *Node, msgs: []Msg };

/// `MD_ParseWorkKind`
const WorkKind = enum { main, main_implicit, node_optional_follow_up, node_children_style_scan };

/// `MD_ParseWorkNode`
const Work = struct {
    kind: WorkKind,
    parent: *Node,
    first_tag: ?*Node = null,
    last_tag: ?*Node = null,
    gathered_flags: Node.Flags = 0,
    counted_newlines: u32 = 0,
};

/// `text`'s tree in `arena`, under a file node named `filename`
/// (`md_parse_from_text`); the messages are the tokenizer's, then the
/// parser's.
pub fn parseText(arena: Allocator, filename: []const u8, text: []const u8) Allocator.Error!Result {
    const t = try token.tokenize(arena, text);
    var r = try parseTokens(arena, filename, text, t.tokens);
    if (t.msgs.len > 0) r.msgs = try std.mem.concat(arena, Msg, &.{ t.msgs, r.msgs });
    return r;
}

/// The tree of `tokens`, cut from `text`, in `arena`
/// (`md_parse_from_text_tokens`).
pub fn parseTokens(arena: Allocator, filename: []const u8, text: []const u8, tokens: []const Token) Allocator.Error!Result {
    var msgs: std.ArrayList(Msg) = .empty;
    const root = try Node.create(arena, .file, 0, filename, text, 0);
    var stack: std.ArrayList(Work) = .empty;
    try stack.append(arena, .{ .kind = .main, .parent = root });
    var i: usize = 0;
    while (i < tokens.len) {
        // an empty stack works on the root, as the reference's `broken_work`
        if (stack.items.len == 0) try stack.append(arena, .{ .kind = .main, .parent = root });
        const top = &stack.items[stack.items.len - 1];
        const tok = tokens[i];
        const s = tok.string(text);
        const reserved = tok.has(tf.reserved);

        if (tok.has(tf.whitespace | tf.comment)) {
            i += 1;
            continue;
        }

        // a label's follow-up: a colon gives it children; anything else, none
        if (top.kind == .node_optional_follow_up) {
            const parent = top.parent;
            _ = stack.pop();
            if (std.mem.eql(u8, s, ":")) {
                try stack.append(arena, .{ .kind = .node_children_style_scan, .parent = parent });
                i += 1;
            }
            continue;
        }

        const in_main = top.kind == .main or top.kind == .main_implicit;
        if (top.kind == .main and reserved and is(s, &.{ ",", ";" })) {
            if (top.parent.last) |last| {
                const comma = std.mem.eql(u8, s, ",");
                last.flags |= if (comma) nf.is_before_comma else nf.is_before_semicolon;
                top.gathered_flags |= if (comma) nf.is_after_comma else nf.is_after_semicolon;
            }
            i += 1;
            continue;
        }
        if (top.kind == .main_implicit and reserved and is(s, &.{ ",", ";" })) {
            _ = stack.pop();
            continue;
        }
        if (in_main and reserved and is(s, &.{ "#", "\\", ":" })) {
            try msgs.append(arena, .{ .kind = .err, .offset = tok.start, .string = try arena.print("Unexpected reserved symbol \"{s}\".", .{s}) });
            i += 1;
            continue;
        }

        // a tag: its label, and children if delimiters follow
        if (in_main and reserved and std.mem.eql(u8, s, "@")) {
            if (i + 1 >= tokens.len or !tokens[i + 1].has(tf.label)) {
                try msgs.append(arena, .{ .kind = .err, .offset = tok.start, .string = "Tag label expected after @ symbol." });
                i += 1;
                continue;
            }
            const label = tokens[i + 1];
            const raw = label.string(text);
            const tag = try Node.create(arena, .tag, Node.flagsFromToken(label.flags), token.contentString(label.flags, raw), raw, tok.start);
            tag.prev = top.last_tag;
            if (top.last_tag) |l| l.next = tag else top.first_tag = tag;
            top.last_tag = tag;
            if (i + 2 < tokens.len and tokens[i + 2].has(tf.reserved) and is(tokens[i + 2].string(text), &.{ "(", "[", "{" })) {
                i += 3;
                try stack.append(arena, .{ .kind = .main, .parent = tag });
            } else {
                i += 2;
            }
            continue;
        }

        // a label: a new node, which may have children
        if (in_main and tok.has(tf.label)) {
            const node = try Node.create(arena, .main, Node.flagsFromToken(tok.flags) | top.gathered_flags, token.contentString(tok.flags, s), s, tok.start);
            top.gathered_flags = 0;
            takeTags(top, node);
            top.parent.pushChild(node);
            try stack.append(arena, .{ .kind = .node_optional_follow_up, .parent = node });
            i += 1;
            continue;
        }

        // a delimiter in a main list: a node without a string
        if (top.kind == .main and reserved and is(s, &.{ "{", "[", "(" })) {
            const node = try Node.create(arena, .main, top.gathered_flags | openFlag(s), "", "", tok.start);
            top.gathered_flags = 0;
            takeTags(top, node);
            top.parent.pushChild(node);
            try stack.append(arena, .{ .kind = .main, .parent = node });
            i += 1;
            continue;
        }

        // after a colon: delimited children, or children to the line's end
        if (top.kind == .node_children_style_scan and reserved and is(s, &.{ "{", "[", "(" })) {
            const parent = top.parent;
            parent.flags |= openFlag(s);
            _ = stack.pop();
            try stack.append(arena, .{ .kind = .main, .parent = parent });
            i += 1;
            continue;
        }
        if (top.kind == .node_children_style_scan and tok.has(tf.newline)) {
            top.counted_newlines += 1;
            i += 1;
            continue;
        }
        if (top.kind == .main_implicit and tok.has(tf.newline)) {
            while (stack.items.len > 0 and stack.items[stack.items.len - 1].kind == .main_implicit) _ = stack.pop();
            i += 1;
            continue;
        }
        if (tok.has(tf.newline)) {
            i += 1;
            continue;
        }
        if (top.kind == .node_children_style_scan) {
            const parent = top.parent;
            const newlines = top.counted_newlines;
            _ = stack.pop();
            if (newlines >= 2) {
                try msgs.append(arena, .{ .kind = .warning, .offset = tok.start, .string = try arena.print("More than two newlines following \"{s}\", which has implicitly-delimited children, resulting in an empty list of children.", .{parent.string}) });
            } else {
                try stack.append(arena, .{ .kind = .main_implicit, .parent = parent });
            }
            continue;
        }

        if (top.kind == .main and reserved and is(s, &.{ "}", "]", ")" })) {
            top.parent.flags |= closeFlag(s);
            _ = stack.pop();
            i += 1;
            continue;
        }
        if (top.kind == .main_implicit and reserved and is(s, &.{ "}", "]", ")" })) {
            _ = stack.pop();
            continue;
        }

        try msgs.append(arena, .{ .kind = .err, .offset = tok.start, .string = try arena.print("Unexpected \"{s}\" token.", .{s}) });
        i += 1;
    }
    return .{ .root = root, .msgs = msgs.items };
}

/// Gives `node` the tags gathered before it.
fn takeTags(work: *Work, node: *Node) void {
    node.first_tag = work.first_tag;
    node.last_tag = work.last_tag;
    var it = work.first_tag;
    while (it) |t| : (it = t.next) t.parent = node;
    work.first_tag = null;
    work.last_tag = null;
}

/// Whether `str` is one of `set`.
fn is(str: []const u8, comptime set: []const []const u8) bool {
    inline for (set) |x| if (std.mem.eql(u8, str, x)) return true;
    return false;
}

fn openFlag(s: []const u8) Node.Flags {
    return switch (s[0]) {
        '{' => nf.has_brace_left,
        '[' => nf.has_bracket_left,
        else => nf.has_paren_left,
    };
}

fn closeFlag(s: []const u8) Node.Flags {
    return switch (s[0]) {
        '}' => nf.has_brace_right,
        ']' => nf.has_bracket_right,
        else => nf.has_paren_right,
    };
}
