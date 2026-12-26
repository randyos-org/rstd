//! The tree of file path components a bake interns every path into. Ported
//! from the RAD Debugger's `lib_rdi_make/rdi_make.c` ("Interned Path
//! Tree") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const model = @import("model.zig");

const Allocator = std.mem.Allocator;

/// `RDIM_BakePathNode`.
pub const BakePathNode = struct {
    next_order: ?*BakePathNode = null,
    parent: ?*BakePathNode = null,
    first_child: ?*BakePathNode = null,
    last_child: ?*BakePathNode = null,
    next_sibling: ?*BakePathNode = null,
    name: []const u8 = "",
    src_file: ?*model.SrcFile = null,
    idx: u32 = 0,
};

/// `RDIM_BakePathTree`: the root, which is not a node of its own, and
/// every node in the order made.
pub const BakePathTree = struct {
    root: BakePathNode = .{},
    first: ?*BakePathNode = null,
    last: ?*BakePathNode = null,
    count: u64 = 0,
};

fn isSlash(c: u8) bool {
    return c == '/' or c == '\\';
}

/// The next component of `string` from `pos.*`: past any separators, but
/// a leading '/' kept as part of the first one ("/usr"). Null at the end.
fn nextComponent(string: []const u8, pos: *usize) ?[]const u8 {
    while (pos.* < string.len) {
        var leading_slash = false;
        if (pos.* > 0) {
            while (pos.* < string.len and isSlash(string[pos.*])) pos.* += 1;
        } else {
            leading_slash = string[0] == '/';
        }
        const first = pos.*;
        if (leading_slash) pos.* += 1;
        while (pos.* < string.len and !isSlash(string[pos.*])) pos.* += 1;
        if (first < pos.*) return string[first..pos.*];
        // A leading '\\' would loop forever in the reference; skip it.
        if (pos.* == 0) pos.* = 1;
    }
    return null;
}

/// Where `sub_dir` leads from `node`: its last child of that name, the
/// parent for "..", the node itself for ".".
fn step(node: *BakePathNode, sub_dir: []const u8) ?*BakePathNode {
    if (node.parent != null and std.mem.eql(u8, sub_dir, "..")) return node.parent;
    if (std.mem.eql(u8, sub_dir, ".")) return node;
    var found: ?*BakePathNode = null;
    var it = node.first_child;
    while (it) |child| : (it = child.next_sibling) {
        if (std.mem.eql(u8, child.name, sub_dir)) found = child;
    }
    return found;
}

/// `rdim_bake_path_node_from_string`: the node `string` leads to; null if
/// a component is missing.
pub fn nodeFromString(tree: *BakePathTree, string: []const u8) ?*BakePathNode {
    var node: *BakePathNode = &tree.root;
    var pos: usize = 0;
    while (nextComponent(string, &pos)) |sub_dir| {
        node = step(node, sub_dir) orelse return null;
    }
    return node;
}

/// `rdim_bake_path_node_idx_from_string`: zero where there is no node.
pub fn nodeIdxFromString(tree: *BakePathTree, string: []const u8) u32 {
    const node = nodeFromString(tree, string) orelse return 0;
    return node.idx;
}

/// `rdim_bake_path_tree_insert`: the node for `string`, making each
/// missing component; names are copied.
pub fn treeInsert(arena: Allocator, tree: *BakePathTree, string: []const u8) Allocator.Error!*BakePathNode {
    var node: *BakePathNode = &tree.root;
    var pos: usize = 0;
    while (nextComponent(string, &pos)) |sub_dir| {
        node = step(node, sub_dir) orelse blk: {
            const child = try arena.create(BakePathNode);
            child.* = .{ .parent = node, .name = try arena.dupe(u8, sub_dir), .idx = @truncate(tree.count) };
            if (tree.last) |l| l.next_order = child else tree.first = child;
            tree.last = child;
            if (node.last_child) |l| l.next_sibling = child else node.first_child = child;
            node.last_child = child;
            tree.count += 1;
            break :blk child;
        };
    }
    return node;
}
