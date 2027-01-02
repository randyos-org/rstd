//! A font's glyphs by the OpenType features a cache asks for (`calt`, its
//! smart kerning and the like, by default; `Cache.setFeatures`): the glyph
//! each character of a line takes, by the characters around it, where a
//! feature replaces one. A ligature stands at its first character, and the
//! characters it took after that are `joined`; a character split into
//! several glyphs keeps the first. Beyond the reference, which
//! draws each character by its own glyph. Lines are kept for the frame they
//! were drawn in and the one after, so that a line drawn again is not
//! shaped again.

const std = @import("std");
const rstd = @import("rstd");
const utf8 = rstd.rgl.font.shape.utf8;
const Plan = rstd.rgl.font.sfnt.tables.GsubTable.Plan;
const Sfnt = rstd.rgl.font.sfnt.Sfnt;
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

const Allocator = std.mem.Allocator;
const Alternates = @This();

/// Null until asked for, then the plan of the cache's features; one of no
/// lookups where the font has none of them.
plan: ?Plan = null,
/// Lines to the glyph of each of their characters as `utf8.decode` reads
/// them, `.notdef` where the font's own stays and `joined` where a ligature
/// before took it; an empty slice where none is replaced. Keys and values
/// are owned.
current: Lines = .empty,
/// The frame before's, moved to `current` as they are drawn again.
previous: Lines = .empty,

const Lines = std.StringHashMapUnmanaged([]const GlyphIndex);

/// A character that a ligature before it took, which draws nothing; no
/// font has a glyph of this index, as a font counts its glyphs in 16 bits.
pub const joined: GlyphIndex = @fromBackingInt(0xFFFF);

pub fn deinit(self: *Alternates, gpa: Allocator) void {
    if (self.plan) |*p| p.deinit(gpa);
    freeLines(gpa, &self.current);
    freeLines(gpa, &self.previous);
    self.* = undefined;
}

/// Forgets the plan and the lines, as the features asked for changed.
pub fn reset(self: *Alternates, gpa: Allocator) void {
    self.deinit(gpa);
    self.* = .{};
}

/// Drops the lines not drawn this frame or the one before.
pub fn frame(self: *Alternates, gpa: Allocator) void {
    freeLines(gpa, &self.previous);
    self.previous = self.current;
    self.current = .empty;
}

/// The glyphs `line` takes in `sfnt` by the features `tags` where they are
/// not the font's own for their characters, as `current` keeps them; empty
/// where none are. The slice is valid until the frame after next. The plan
/// is made from `tags` the first time; `reset` before asking for others.
pub fn glyphsOf(self: *Alternates, gpa: Allocator, sfnt: *const Sfnt, tags: []const [4]u8, line: []const u8) Allocator.Error![]const GlyphIndex {
    if (self.current.get(line)) |g| return g;
    try self.current.ensureUnusedCapacity(gpa, 1);
    if (self.previous.fetchRemove(line)) |e| {
        self.current.putAssumeCapacityNoClobber(e.key, e.value);
        return e.value;
    }
    const plan = try self.planOf(gpa, sfnt, tags);
    const key = try gpa.dupe(u8, line);
    errdefer gpa.free(key);
    const glyphs = try shape(gpa, sfnt, plan, line);
    self.current.putAssumeCapacityNoClobber(key, glyphs);
    return glyphs;
}

fn planOf(self: *Alternates, gpa: Allocator, sfnt: *const Sfnt, tags: []const [4]u8) Allocator.Error!*const Plan {
    if (self.plan == null) self.plan = if (sfnt.gsub) |gsub| try .init(gpa, gsub, tags) else .empty;
    // zwanzig-disable-next-line optional-unwrap -- set just above
    return &self.plan.?;
}

/// `line`'s replaced glyphs, the caller's; empty where none are.
fn shape(gpa: Allocator, sfnt: *const Sfnt, plan: *const Plan, line: []const u8) Allocator.Error![]const GlyphIndex {
    if (plan.lookups.len == 0) return &.{};
    var own: std.ArrayList(GlyphIndex) = try .initCapacity(gpa, line.len);
    defer own.deinit(gpa);
    var i: usize = 0;
    while (i < line.len) {
        const d = utf8.decode(line[i..]);
        i += d.size;
        // a tab is drawn as a space
        const cp: ?u21 = if (d.codepoint == '\t') ' ' else d.codepoint;
        own.appendAssumeCapacity(if (cp) |c| sfnt.getGlyphIndex(c) orelse .notdef else .notdef);
    }
    const n = own.items.len;
    // room for glyphs split in more
    const room = 2 * n + Plan.max_sequence;
    const glyphs = try gpa.alloc(GlyphIndex, room);
    defer gpa.free(glyphs);
    const clusters = try gpa.alloc(u32, room);
    defer gpa.free(clusters);
    @memcpy(glyphs[0..n], own.items);
    var buf: Plan.Buffer = .init(glyphs, clusters, n);
    plan.apply(&buf);
    const out = try gpa.alloc(GlyphIndex, n);
    errdefer gpa.free(out);
    var changed = false;
    // each cluster's glyphs to its characters in turn; those left over are
    // joined, and glyphs left over are not drawn
    var k: usize = 0;
    while (k < buf.glyphs.len) {
        const first = buf.clusters[k];
        var end = k + 1;
        while (end < buf.glyphs.len and buf.clusters[end] == first) end += 1;
        const next = if (end < buf.glyphs.len) buf.clusters[end] else n;
        for (first..next, 0..) |c, j| {
            const g = if (j < end - k) buf.glyphs[k + j] else joined;
            out[c] = if (g == own.items[c]) .notdef else g;
            if (g != own.items[c]) changed = true;
        }
        k = end;
    }
    if (changed) return out;
    gpa.free(out);
    return &.{};
}

fn freeLines(gpa: Allocator, lines: *Lines) void {
    var it = lines.iterator();
    while (it.next()) |e| {
        gpa.free(e.key_ptr.*);
        gpa.free(e.value_ptr.*);
    }
    lines.deinit(gpa);
}
