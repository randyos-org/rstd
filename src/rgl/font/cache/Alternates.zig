//! A font's contextual alternates (`calt`, its smart kerning and the like):
//! the glyph each character of a line takes, by the characters around it,
//! where the font's `calt` replaces one. Beyond the reference, which draws
//! each character by its own glyph. Lines are kept for the frame they were
//! drawn in and the one after, so that a line drawn again is not shaped
//! again; a font's alternates leave each glyph's advance as it is in a
//! monospaced font, but not necessarily in others.

const std = @import("std");
const utf8 = @import("../shape/utf8.zig");
const Plan = @import("../sfnt/tables/gsub/Plan.zig");
const Sfnt = @import("../sfnt/Sfnt.zig");
const GlyphIndex = @import("../sfnt/types.zig").GlyphIndex;

const Allocator = std.mem.Allocator;
const Alternates = @This();

/// Null until asked for, then the font's `calt`; one of no lookups where
/// it has none.
plan: ?Plan = null,
/// Lines to the glyph of each of their characters as `utf8.decode` reads
/// them, `.notdef` where the font's own stays; an empty slice where none
/// is replaced. Keys and values are owned.
current: Lines = .empty,
/// The frame before's, moved to `current` as they are drawn again.
previous: Lines = .empty,

const Lines = std.StringHashMapUnmanaged([]const GlyphIndex);

const features = [_][4]u8{"calt".*};

pub fn deinit(self: *Alternates, gpa: Allocator) void {
    if (self.plan) |*p| p.deinit(gpa);
    freeLines(gpa, &self.current);
    freeLines(gpa, &self.previous);
    self.* = undefined;
}

/// Drops the lines not drawn this frame or the one before.
pub fn frame(self: *Alternates, gpa: Allocator) void {
    freeLines(gpa, &self.previous);
    self.previous = self.current;
    self.current = .empty;
}

/// The glyphs `line` takes in `sfnt` where they are not the font's own for
/// their characters, as `current` keeps them; empty where none are. The
/// slice is valid until the frame after next.
pub fn glyphsOf(self: *Alternates, gpa: Allocator, sfnt: *const Sfnt, line: []const u8) Allocator.Error![]const GlyphIndex {
    if (self.current.get(line)) |g| return g;
    try self.current.ensureUnusedCapacity(gpa, 1);
    if (self.previous.fetchRemove(line)) |e| {
        self.current.putAssumeCapacityNoClobber(e.key, e.value);
        return e.value;
    }
    const plan = try self.planOf(gpa, sfnt);
    const key = try gpa.dupe(u8, line);
    errdefer gpa.free(key);
    const glyphs = try shape(gpa, sfnt, plan, line);
    self.current.putAssumeCapacityNoClobber(key, glyphs);
    return glyphs;
}

fn planOf(self: *Alternates, gpa: Allocator, sfnt: *const Sfnt) Allocator.Error!*const Plan {
    if (self.plan == null) self.plan = if (sfnt.gsub) |gsub| try .init(gpa, gsub, &features) else .empty;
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
    const out = try gpa.dupe(GlyphIndex, own.items);
    errdefer gpa.free(out);
    plan.apply(out);
    var changed = false;
    for (out, own.items) |*o, g| {
        if (o.* == g) o.* = .notdef else changed = true;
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
