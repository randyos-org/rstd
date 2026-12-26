//! A node of a metadesk tree: a string (an identifier, a number, a string
//! literal's contents or a symbol), its children and its tags.
//!
//! After `MD_Node` and its functions (`src/mdesk/mdesk.h`, `mdesk.c`),
//! commit d33d0a49 of EpicGames/raddebugger; MIT, Copyright (c) Epic Games
//! Tools.

const std = @import("std");
const token = @import("token.zig");

const Allocator = std.mem.Allocator;

const Node = @This();

/// `MD_NodeKind`
pub const Kind = enum { file, error_marker, main, tag };

/// `MD_NodeFlags`
pub const Flags = u32;
pub const flag = struct {
    pub const has_paren_left: Flags = 1 << 0;
    pub const has_paren_right: Flags = 1 << 1;
    pub const has_bracket_left: Flags = 1 << 2;
    pub const has_bracket_right: Flags = 1 << 3;
    pub const has_brace_left: Flags = 1 << 4;
    pub const has_brace_right: Flags = 1 << 5;
    pub const is_before_semicolon: Flags = 1 << 6;
    pub const is_after_semicolon: Flags = 1 << 7;
    pub const is_before_comma: Flags = 1 << 8;
    pub const is_after_comma: Flags = 1 << 9;
    pub const string_single_quote: Flags = 1 << 10;
    pub const string_double_quote: Flags = 1 << 11;
    pub const string_tick: Flags = 1 << 12;
    pub const string_triplet: Flags = 1 << 13;
    pub const numeric: Flags = 1 << 14;
    pub const identifier: Flags = 1 << 15;
    pub const string_literal: Flags = 1 << 16;
    pub const symbol: Flags = 1 << 17;
};

kind: Kind,
flags: Flags = 0,
/// Without a string literal's quotes; escapes stay as written.
string: []const u8,
/// As written.
raw_string: []const u8,
/// Where it starts in the text.
offset: usize = 0,
parent: ?*Node = null,
first: ?*Node = null,
last: ?*Node = null,
next: ?*Node = null,
prev: ?*Node = null,
first_tag: ?*Node = null,
last_tag: ?*Node = null,

/// A new node without links, in `arena` (`md_push_node`).
pub fn create(arena: Allocator, kind: Kind, flags: Flags, string: []const u8, raw_string: []const u8, offset: usize) Allocator.Error!*Node {
    const n = try arena.create(Node);
    n.* = .{ .kind = kind, .flags = flags, .string = string, .raw_string = raw_string, .offset = offset };
    return n;
}

/// A main node whose string and raw string are `string`, the last child of
/// `parent` if there is one, as the config's nodes are made (`cfg_node_new`,
/// `src/config/config_core.c`).
pub fn new(arena: Allocator, parent: ?*Node, string: []const u8) Allocator.Error!*Node {
    const n = try create(arena, .main, 0, string, string, 0);
    if (parent) |p| p.pushChild(n);
    return n;
}

/// The node flags of a token's (`md_node_flags_from_token_flags`).
pub fn flagsFromToken(f: token.Flags) Flags {
    const t = token.flag;
    var out: Flags = 0;
    if (f & t.identifier != 0) out |= flag.identifier;
    if (f & t.numeric != 0) out |= flag.numeric;
    if (f & t.string_literal != 0) out |= flag.string_literal;
    if (f & t.symbol != 0) out |= flag.symbol;
    if (f & t.string_single_quote != 0) out |= flag.string_single_quote;
    if (f & t.string_double_quote != 0) out |= flag.string_double_quote;
    if (f & t.string_tick != 0) out |= flag.string_tick;
    if (f & t.string_triplet != 0) out |= flag.string_triplet;
    return out;
}

/// Makes `child` the last child (`md_node_push_child`).
pub fn pushChild(self: *Node, child: *Node) void {
    child.parent = self;
    child.prev = self.last;
    child.next = null;
    if (self.last) |l| l.next = child else self.first = child;
    self.last = child;
}

/// The first child whose string is `string` (`md_child_from_string`).
pub fn childFromString(self: *const Node, string: []const u8) ?*Node {
    var it = self.first;
    while (it) |c| : (it = c.next) if (std.mem.eql(u8, c.string, string)) return c;
    return null;
}

/// The first tag whose string is `string` (`md_tag_from_string`).
pub fn tagFromString(self: *const Node, string: []const u8) ?*Node {
    var it = self.first_tag;
    while (it) |c| : (it = c.next) if (std.mem.eql(u8, c.string, string)) return c;
    return null;
}

pub fn childCount(self: *const Node) usize {
    var n: usize = 0;
    var it = self.first;
    while (it) |c| : (it = c.next) n += 1;
    return n;
}

/// The next node of a depth-first walk of `root`'s tree, before the
/// children, and how many levels it goes down (one at most) or up
/// (`MD_NodeRec`, `md_node_rec_depth_first_pre`).
pub const Rec = struct { next: ?*Node, push_count: u32 = 0, pop_count: u32 = 0 };

pub fn recDepthFirstPre(self: *Node, root: *const Node) Rec {
    if (self.first) |f| return .{ .next = f, .push_count = 1 };
    var rec: Rec = .{ .next = null };
    var p: ?*Node = self;
    while (p) |n| : ({
        p = n.parent;
        rec.pop_count += 1;
    }) {
        if (n == root) break;
        if (n.next) |s| {
            rec.next = s;
            break;
        }
    }
    return rec;
}
