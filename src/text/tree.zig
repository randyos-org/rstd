//! The pieces of a text in order, as a treap: each node is a piece of one
//! of the text's two sources, and keeps the bytes and newlines of its
//! subtree, so that an offset, a line or a split is found in logarithmic
//! time. Nodes are made by the caller; a split that cuts a piece takes one
//! from the spares it is given, so that it cannot fail.

const std = @import("std");

/// Where a piece's bytes are: the text it was made from, or what was added.
pub const Source = enum(u1) { original, added };

/// A source's bytes and the offsets of its newlines, in order.
pub const Store = struct {
    bytes: []const u8,
    newlines: []const u64,
};

pub const Piece = struct {
    source: Source,
    /// In its source.
    start: u64,
    len: u64,
    /// The index in its source's newlines of the first one at or after `start`.
    lf_first: u64,
    lf_count: u64,
};

pub const Node = struct {
    piece: Piece,
    left: ?*Node = null,
    right: ?*Node = null,
    priority: u32,
    /// Of the subtree.
    len: u64 = 0,
    lf: u64 = 0,
};

/// Nodes the tree operations take when they cut a piece.
pub const Spares = struct {
    list: ?*Node = null,
    count: usize = 0,

    pub fn push(self: *Spares, n: *Node) void {
        n.left = null;
        n.right = self.list;
        self.list = n;
        self.count += 1;
    }

    /// Panics when there are none: the caller reserves enough first.
    pub fn pop(self: *Spares) *Node {
        const n = self.list orelse @panic("text: no spare node");
        self.list = n.right;
        n.right = null;
        self.count -= 1;
        return n;
    }
};

pub fn len(n: ?*const Node) u64 {
    return if (n) |x| x.len else 0;
}

pub fn lf(n: ?*const Node) u64 {
    return if (n) |x| x.lf else 0;
}

pub fn update(n: *Node) void {
    n.len = n.piece.len + len(n.left) + len(n.right);
    n.lf = n.piece.lf_count + lf(n.left) + lf(n.right);
}

/// The tree of `a`'s pieces then `b`'s.
pub fn merge(a: ?*Node, b: ?*Node) ?*Node {
    const x = a orelse return b;
    const y = b orelse return a;
    if (x.priority > y.priority) {
        x.right = merge(x.right, y);
        update(x);
        return x;
    }
    y.left = merge(x, y.left);
    update(y);
    return y;
}

pub const Split = struct { left: ?*Node, right: ?*Node };

/// The first `at` bytes and the rest; a cut piece's second half takes a
/// node from `spares`.
pub fn split(stores: *const [2]Store, spares: *Spares, root: ?*Node, at: u64) Split {
    const n = root orelse return .{ .left = null, .right = null };
    const left_len = len(n.left);
    if (at <= left_len) {
        const s = split(stores, spares, n.left, at);
        n.left = s.right;
        update(n);
        return .{ .left = s.left, .right = n };
    }
    if (at >= left_len + n.piece.len) {
        const s = split(stores, spares, n.right, at - left_len - n.piece.len);
        n.right = s.left;
        update(n);
        return .{ .left = n, .right = s.right };
    }
    // the cut is inside this piece
    const halves = cutPiece(stores, n.piece, at - left_len);
    const rest = n.right;
    n.piece = halves[0];
    n.right = null;
    update(n);
    const second = spares.pop();
    second.piece = halves[1];
    update(second);
    return .{ .left = n, .right = merge(second, rest) };
}

/// `p` cut after `at` bytes, `0 < at < p.len`.
pub fn cutPiece(stores: *const [2]Store, p: Piece, at: u64) [2]Piece {
    const nl = stores[@backingInt(p.source)].newlines;
    const first: usize = @intCast(p.lf_first);
    const end: usize = @intCast(p.lf_first + p.lf_count);
    const lf_mid: u64 = first + lowerBound(nl[first..end], p.start + at);
    return .{
        .{ .source = p.source, .start = p.start, .len = at, .lf_first = p.lf_first, .lf_count = lf_mid - p.lf_first },
        .{ .source = p.source, .start = p.start + at, .len = p.len - at, .lf_first = lf_mid, .lf_count = p.lf_first + p.lf_count - lf_mid },
    };
}

/// The index of the first item not less than `x`.
pub fn lowerBound(items: []const u64, x: u64) usize {
    var lo: usize = 0;
    var hi: usize = items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (items[mid] < x) lo = mid + 1 else hi = mid;
    }
    return lo;
}

/// The piece holding offset `at` (the last one when `at` is the end) and
/// where it starts in the text; null for an empty tree.
pub const Found = struct { node: *Node, start: u64 };

pub fn find(root: ?*Node, at: u64) ?Found {
    var n = root orelse return null;
    var base: u64 = 0;
    while (true) {
        const left_len = len(n.left);
        if (at < base + left_len) {
            n = n.left orelse unreachable;
        } else if (at < base + left_len + n.piece.len or n.right == null) {
            return .{ .node = n, .start = base + left_len };
        } else {
            base += left_len + n.piece.len;
            n = n.right orelse unreachable;
        }
    }
}

/// How many newlines there are before offset `at`.
pub fn newlinesBefore(stores: *const [2]Store, root: ?*Node, at: u64) u64 {
    var n = root orelse return 0;
    var base: u64 = 0;
    var count: u64 = 0;
    while (true) {
        const left_len = len(n.left);
        if (at < base + left_len) {
            n = n.left orelse unreachable;
            continue;
        }
        const p = n.piece;
        if (at < base + left_len + p.len) {
            const nl = stores[@backingInt(p.source)].newlines;
            const first: usize = @intCast(p.lf_first);
            const end: usize = @intCast(p.lf_first + p.lf_count);
            const rel = at - base - left_len;
            return count + lf(n.left) + lowerBound(nl[first..end], p.start + rel);
        }
        count += lf(n.left) + p.lf_count;
        base += left_len + p.len;
        n = n.right orelse return count;
    }
}

/// The offset just after newline `k` (0-based); `k` is less than the
/// tree's newline count.
pub fn afterNewline(stores: *const [2]Store, root: ?*Node, k: u64) u64 {
    var n = root orelse return 0;
    var base: u64 = 0;
    var rest = k;
    while (true) {
        const left_lf = lf(n.left);
        if (rest < left_lf) {
            n = n.left orelse unreachable;
            continue;
        }
        const p = n.piece;
        if (rest < left_lf + p.lf_count) {
            const nl = stores[@backingInt(p.source)].newlines;
            const at = nl[@intCast(p.lf_first + rest - left_lf)];
            return base + len(n.left) + (at - p.start) + 1;
        }
        rest -= left_lf + p.lf_count;
        base += len(n.left) + p.len;
        n = n.right orelse return base;
    }
}

/// Gives the nodes of a subtree to `spares`.
pub fn release(spares: *Spares, root: ?*Node) void {
    const n = root orelse return;
    release(spares, n.left);
    release(spares, n.right);
    spares.push(n);
}
