//! The lookups some features of a `GSUB` table ask for (`features.zig`),
//! applied in the order of the lookup list, each through the whole string,
//! as HarfBuzz applies them, of the types `substitute.zig` applies; a
//! ligature makes one glyph of several, which keeps the first one's
//! cluster, and a multiple substitution several of one (`Buffer`). The lookups are read once (`read.zig`): each
//! subtable with the glyphs it may start at, single and alternate
//! substitutions as maps, and chained contexts of format 3, which fonts use
//! most, with their coverages as sets; the rest is read from the table as
//! it applies.

const std = @import("std");
const rstd = @import("rstd");
pub const Buffer = @import("Buffer.zig");
const GsubTable = rstd.rgl.font.sfnt.tables.GsubTable;
const Glyphs = @import("Glyphs.zig");
const Reader = @import("../Reader.zig");
const read = @import("read.zig");
const substitute = @import("substitute.zig");

const Allocator = std.mem.Allocator;
const Plan = @This();

/// Holds all of the plan but `table`.
arena: std.heap.ArenaAllocator.State = .{},
table: Reader,
/// In the order of the lookup list.
lookups: []const Lookup = &.{},
/// The coverages of the chained contexts, which `Chain` counts in.
coverages: []const Glyphs = &.{},
/// The single and alternate substitutions a context's records name, by
/// lookup index.
singles: std.AutoHashMapUnmanaged(u16, Single) = .empty,

pub const Lookup = struct {
    /// The glyphs one of its subtables may start at.
    starts: Glyphs,
    /// For a single or alternate substitution, all its subtables at once.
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

/// Glyphs to what a single substitution, or an alternate substitution's
/// first alternate, replaces them with.
pub const Single = std.AutoHashMapUnmanaged(u16, u16);

pub const empty: Plan = .{ .table = .{ .data = &.{} } };

/// The plan of the features `tags` of `gsub`; empty where none of them has
/// a lookup it keeps. A table whose offsets are wrong gives the lookups it
/// can read.
pub const init = read.plan;

/// The longest sequence a multiple substitution is followed for.
pub const max_sequence = substitute.max_sequence;

pub fn deinit(self: *Plan, gpa: Allocator) void {
    self.arena.promote(gpa).deinit();
    self.* = undefined;
}

/// Replaces the glyphs of `buf` by the lookups', one after the other, each
/// through the whole string.
pub fn apply(self: *const Plan, buf: *Buffer) void {
    for (self.lookups) |*l| {
        var i: usize = 0;
        while (i < buf.glyphs.len) {
            if (!l.starts.has(buf.glyphs[i])) {
                i += 1;
                continue;
            }
            if (l.single) |*m| {
                if (m.get(@backingInt(buf.glyphs[i]))) |g| buf.glyphs[i] = @fromBackingInt(g);
                i += 1;
                continue;
            }
            var next: ?usize = null;
            for (l.subtables) |*s| {
                if (!s.starts.has(buf.glyphs[i])) continue;
                next = if (s.chain) |*c| self.applyChain(c, buf, i) else substitute.applySubtable(self.table, s.kind, s.at, buf, i, 0) catch null;
                if (next != null) break;
            }
            i = next orelse i + 1;
        }
    }
}

/// Where `c` matches at `buf.glyphs[i]`, its lookups applied, the place
/// after its input; else null.
fn applyChain(self: *const Plan, c: *const Chain, buf: *Buffer, i: usize) ?usize {
    const glyphs = buf.glyphs;
    const ic = c.input.len;
    if (ic == 0 or i + ic + c.lookahead.len > glyphs.len or c.backtrack.len > i) return null;
    for (c.input, 0..) |k, j| if (!self.coverages[k].has(glyphs[i + j])) return null;
    for (c.backtrack, 0..) |k, j| if (!self.coverages[k].has(glyphs[i - 1 - j])) return null;
    for (c.lookahead, 0..) |k, j| if (!self.coverages[k].has(glyphs[i + ic + j])) return null;
    var input: substitute.Input = .init(i, ic);
    for (c.records) |r| {
        const at = input.of(r.seq) orelse continue;
        if (self.singles.get(r.lookup)) |m| {
            if (m.get(@backingInt(buf.glyphs[at]))) |g| buf.glyphs[at] = @fromBackingInt(g);
        } else {
            const nested = substitute.lookupAt(self.table, r.lookup) catch continue;
            const before = buf.glyphs.len;
            _ = substitute.applyAt(self.table, nested, buf, at, 1) catch {};
            input.resized(r.seq, before, buf.glyphs.len);
        }
    }
    return input.end;
}
