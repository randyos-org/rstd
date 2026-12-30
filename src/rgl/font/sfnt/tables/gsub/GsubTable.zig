//! The `GSUB` table (Glyph Substitution): its ligatures (`ligate`), lookups
//! of type 4, alone or as extensions (type 7), which is what an emoji font
//! draws a sequence of characters as one glyph with; and the substitutions
//! of some features that leave one glyph for each (`Plan`), which
//! contextual alternates are. Multiple and alternate substitution, contexts
//! of type 5 and reverse chains are passed over, and so are lookup flags.
//! Reads are checked: a table whose offsets are wrong substitutes nothing
//! where they are.

const bytes = @import("../../../../../bytes.zig");
const Coverage = @import("../gpos/Coverage.zig");
const Reader = @import("../Reader.zig");
const GlyphIndex = @import("../../types.zig").GlyphIndex;

const GsubTable = @This();

table: Reader,

pub const Error = Reader.Error;

/// A glyph of a string, and how much of the string it stands for in what
/// the caller counts it in (bytes, characters).
pub const Item = struct { glyph: GlyphIndex, len: u16 };

pub fn init(table_data: []const u8, check: bool) Error!GsubTable {
    const table: Reader = .{ .data = table_data };
    if (check) _ = try table.int(u16, 8);
    return .{ .table = table };
}

/// Replaces in place what the ligature lookups of the features tagged
/// `tags` replace, in any script, a ligature standing for the lengths of
/// all it is made of; the glyphs left, from the start of `items`.
pub fn ligate(self: GsubTable, tags: []const [4]u8, items: []Item) []Item {
    var n = items.len;
    const list = self.table.int(u16, 8) catch return items;
    const count = self.table.int(u16, list) catch return items;
    for (0..count) |index| {
        if (n < 2) break;
        if (!(self.inFeature(tags, @intCast(index)) catch false)) continue;
        const at = self.table.int(u16, @as(usize, list) + 2 + 2 * index) catch continue;
        n = self.applyLookup(@as(usize, list) + at, items[0..n]) catch n;
    }
    return items[0..n];
}

/// Whether a feature with one of `tags` uses the lookup `index`.
fn inFeature(self: GsubTable, tags: []const [4]u8, index: u16) Error!bool {
    const t = self.table;
    const list: usize = try t.int(u16, 6);
    for (0..try t.int(u16, list)) |i| {
        const record = list + 2 + 6 * i;
        const tag = try t.int(u32, record);
        for (tags) |wanted| {
            if (bytes.getU32BE(&wanted) == tag) break;
        } else continue;
        const feature = list + try t.int(u16, record + 4);
        for (0..try t.int(u16, feature + 2)) |k| {
            if (try t.int(u16, feature + 4 + 2 * k) == index) return true;
        }
    }
    return false;
}

/// The count of glyphs the lookup at `lookup` leaves.
fn applyLookup(self: GsubTable, lookup: usize, items: []Item) Error!usize {
    const kind = try self.table.int(u16, lookup);
    if (kind != 4 and kind != 7) return items.len;
    const subtables = try self.table.int(u16, lookup + 4);
    var n = items.len;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        for (0..subtables) |s| {
            var at = lookup + try self.table.int(u16, lookup + 6 + 2 * s);
            if (kind == 7) {
                if (try self.table.int(u16, at + 2) != 4) continue;
                at += try self.table.int(u32, at + 4);
            }
            const found = try self.ligatureAt(at, items[i..n]) orelse continue;
            var len: u16 = 0;
            for (items[i..][0..found.count]) |item| len +|= item.len;
            items[i] = .{ .glyph = found.glyph, .len = len };
            @memmove(items[i + 1 ..][0 .. n - i - found.count], items[i + found.count .. n]);
            n -= found.count - 1;
            break;
        }
    }
    return n;
}

const Ligature = struct { glyph: GlyphIndex, count: usize };

/// The first ligature of the subtable at `at` that `items` begin with.
fn ligatureAt(self: GsubTable, at: usize, items: []const Item) Error!?Ligature {
    const t = self.table;
    if (try t.int(u16, at) != 1) return null;
    const covered = at + try t.int(u16, at + 2);
    if (covered > t.data.len) return error.EndOfStream;
    const coverage: Coverage = .{ .table_data = t.data[covered..] };
    if (!coverage.isWhole()) return error.EndOfStream;
    const index = coverage.index(items[0].glyph) orelse return null;
    if (index >= try t.int(u16, at + 4)) return null;
    const set = at + try t.int(u16, at + 6 + 2 * @as(usize, index));
    next: for (0..try t.int(u16, set)) |i| {
        const ligature = set + try t.int(u16, set + 2 + 2 * i);
        const count: usize = try t.int(u16, ligature + 2);
        if (count == 0 or count > items.len) continue;
        for (items[1..count], 0..) |item, k| {
            if (try t.int(u16, ligature + 4 + 2 * k) != @backingInt(item.glyph)) continue :next;
        }
        return .{ .glyph = @fromBackingInt(try t.int(u16, ligature)), .count = count };
    }
    return null;
}

pub const Plan = @import("Plan.zig");

test {
    _ = @import("_test/gsub.zig");
    _ = @import("_test/contextual.zig");
}
