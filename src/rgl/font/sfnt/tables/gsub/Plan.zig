//! The lookups some features of a `GSUB` table ask for (`features.zig`),
//! applied in the order of the lookup list, each through the whole string,
//! as HarfBuzz applies them. Only the substitutions that leave one glyph
//! for each (`substitute.zig`) are kept, so a plan never changes how many
//! glyphs a string has. The lookups are read once (`read.zig`): each
//! subtable with the glyphs it may start at, single substitutions as maps,
//! and chained contexts of format 3, which fonts use most, with their
//! coverages as sets; the rest is read from the table as it applies.

const std = @import("std");
const GsubTable = @import("GsubTable.zig");
const Glyphs = @import("Glyphs.zig");
const Reader = @import("../Reader.zig");
const read = @import("read.zig");
const substitute = @import("substitute.zig");
const GlyphIndex = @import("../../types.zig").GlyphIndex;

const Allocator = std.mem.Allocator;
const Plan = @This();

/// Holds all of the plan but `table`.
arena: std.heap.ArenaAllocator.State = .{},
table: Reader,
/// In the order of the lookup list.
lookups: []const Lookup = &.{},
/// The coverages of the chained contexts, which `Chain` counts in.
coverages: []const Glyphs = &.{},
/// The single substitutions a context's records name, by lookup index.
singles: std.AutoHashMapUnmanaged(u16, Single) = .empty,

pub const Lookup = struct {
    /// The glyphs one of its subtables may start at.
    starts: Glyphs,
    /// For a single substitution, all its subtables at once.
    single: ?Single = null,
    subtables: []const Subtable = &.{},
};

pub const Subtable = struct {
    /// Its type, an extension's (type 7) the one it holds.
    kind: u16,
    /// From the table's start.
    at: usize,
    /// The glyphs it may start at.
    starts: Glyphs,
    /// A chained context of format 3, read; null for one read as it applies.
    chain: ?Chain = null,
};

/// The coverages of a chained context of format 3, as indices of
/// `coverages`, and the lookups it applies where it matches.
pub const Chain = struct {
    backtrack: []const u16,
    input: []const u16,
    lookahead: []const u16,
    records: []const Record,
};

pub const Record = struct { seq: u16, lookup: u16 };

/// Glyphs to what a single substitution replaces them with.
pub const Single = std.AutoHashMapUnmanaged(u16, u16);

pub const empty: Plan = .{ .table = .{ .data = &.{} } };

/// The plan of the features `tags` of `gsub`; empty where none of them has
/// a lookup it keeps. A table whose offsets are wrong gives the lookups it
/// can read.
pub const init = read.plan;

pub fn deinit(self: *Plan, gpa: Allocator) void {
    self.arena.promote(gpa).deinit();
    self.* = undefined;
}

/// Replaces `glyphs` in place by the lookups', one after the other, each
/// through the whole string.
pub fn apply(self: *const Plan, glyphs: []GlyphIndex) void {
    for (self.lookups) |*l| {
        var i: usize = 0;
        while (i < glyphs.len) {
            if (!l.starts.has(glyphs[i])) {
                i += 1;
                continue;
            }
            if (l.single) |*m| {
                if (m.get(@backingInt(glyphs[i]))) |g| glyphs[i] = @fromBackingInt(g);
                i += 1;
                continue;
            }
            var next: ?usize = null;
            for (l.subtables) |*s| {
                if (!s.starts.has(glyphs[i])) continue;
                next = if (s.chain) |*c| self.applyChain(c, glyphs, i) else substitute.applySubtable(self.table, s.kind, s.at, glyphs, i, 0) catch null;
                if (next != null) break;
            }
            i = next orelse i + 1;
        }
    }
}

/// Where `c` matches at `glyphs[i]`, its lookups applied, the place after
/// its input; else null.
fn applyChain(self: *const Plan, c: *const Chain, glyphs: []GlyphIndex, i: usize) ?usize {
    const ic = c.input.len;
    if (ic == 0 or i + ic + c.lookahead.len > glyphs.len or c.backtrack.len > i) return null;
    for (c.input, 0..) |k, j| if (!self.coverages[k].has(glyphs[i + j])) return null;
    for (c.backtrack, 0..) |k, j| if (!self.coverages[k].has(glyphs[i - 1 - j])) return null;
    for (c.lookahead, 0..) |k, j| if (!self.coverages[k].has(glyphs[i + ic + j])) return null;
    for (c.records) |r| {
        if (r.seq >= ic) continue;
        const at = i + r.seq;
        if (self.singles.get(r.lookup)) |m| {
            if (m.get(@backingInt(glyphs[at]))) |g| glyphs[at] = @fromBackingInt(g);
        } else {
            const nested = substitute.lookupAt(self.table, r.lookup) catch continue;
            _ = substitute.applyAt(self.table, nested, glyphs, at, 1) catch {};
        }
    }
    return i + ic;
}
