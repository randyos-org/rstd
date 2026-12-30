//! Substitutions that leave one glyph for each: single substitution (type
//! 1, both formats) and chained contexts (type 6, the three formats) whose
//! nested lookups do the same, alone or as extensions (type 7), at one
//! place in a string of glyphs, as HarfBuzz applies them
//! (`hb-ot-layout-gsubgpos.hh`, `hb-ot-layout-gsub-table.hh`). Lookup flags
//! are passed over, as `GsubTable.ligate` does; a nested lookup of another
//! type does nothing.

const ClassDef = @import("../gpos/ClassDef.zig");
const Coverage = @import("../gpos/Coverage.zig");
const Reader = @import("../Reader.zig");
const GlyphIndex = @import("../../types.zig").GlyphIndex;

pub const Error = Reader.Error;

/// How deep lookups nest in contexts; HarfBuzz allows 64, which a font
/// made to be slow could make take far longer.
pub const max_depth = 8;

/// Applies the lookup at `lookup`, an offset in `t`, to `glyphs[i]`: the
/// place after what its first subtable that applies there took, or null
/// where none applies.
pub fn applyAt(t: Reader, lookup: usize, glyphs: []GlyphIndex, i: usize, depth: usize) Error!?usize {
    const kind = try t.int(u16, lookup);
    for (0..try t.int(u16, lookup + 4)) |s| {
        var at = lookup + try t.int(u16, lookup + 6 + 2 * s);
        var k = kind;
        if (kind == 7) {
            k = try t.int(u16, at + 2);
            at += try t.int(u32, at + 4);
        }
        if (try applySubtable(t, k, at, glyphs, i, depth)) |end| return end;
    }
    return null;
}

/// Applies the subtable at `at` of type `kind`, an extension's the type it
/// holds, to `glyphs[i]`: the place after what it took, or null where it
/// does not apply.
pub fn applySubtable(t: Reader, kind: u16, at: usize, glyphs: []GlyphIndex, i: usize, depth: usize) Error!?usize {
    switch (kind) {
        1 => if (try single(t, at, glyphs[i])) |g| {
            glyphs[i] = g;
            return i + 1;
        },
        6 => return chain(t, at, glyphs, i, depth),
        else => {},
    }
    return null;
}

/// The offset in `t` of the lookup `index`.
pub fn lookupAt(t: Reader, index: u16) Error!usize {
    const list: usize = try t.int(u16, 8);
    if (index >= try t.int(u16, list)) return error.EndOfStream;
    return list + try t.int(u16, list + 2 + 2 * @as(usize, index));
}

/// What the single substitution subtable at `at` replaces `glyph` with.
fn single(t: Reader, at: usize, glyph: GlyphIndex) Error!?GlyphIndex {
    const index = try coverageIndex(t, at + try t.int(u16, at + 2), glyph) orelse return null;
    switch (try t.int(u16, at)) {
        // the sum modulo 65536
        1 => return @fromBackingInt(@backingInt(glyph) +% @as(u16, @bitCast(try t.int(i16, at + 4)))),
        2 => {
            if (index >= try t.int(u16, at + 4)) return null;
            return @fromBackingInt(try t.int(u16, at + 6 + 2 * @as(usize, index)));
        },
        else => return null,
    }
}

/// Where the chained context subtable at `at` matches at `glyphs[i]`, its
/// nested lookups applied, the place after its input; else null.
fn chain(t: Reader, at: usize, glyphs: []GlyphIndex, i: usize, depth: usize) Error!?usize {
    return switch (try t.int(u16, at)) {
        1 => chainByGlyphs(t, at, glyphs, i, depth),
        2 => chainByClasses(t, at, glyphs, i, depth),
        3 => chainByCoverages(t, at, glyphs, i, depth),
        else => null,
    };
}

/// What a sequence of a rule is matched against.
const Match = union(enum) {
    glyphs,
    classes: ClassDef,
    coverages: usize,

    /// Whether `glyph` is the value at `at`: a glyph, a class, or the
    /// offset of a coverage from `base`.
    fn is(self: Match, t: Reader, at: usize, glyph: GlyphIndex) Error!bool {
        const v = try t.int(u16, at);
        return switch (self) {
            .glyphs => v == @backingInt(glyph),
            .classes => |c| v == c.classOf(glyph),
            .coverages => |base| try coverageIndex(t, base + v, glyph) != null,
        };
    }
};

/// The rule at `rule`: its backtrack, its input after the first glyph
/// (`input_rest`, the whole input), its lookahead and its lookups; the
/// place after its input where it matches.
fn rule(t: Reader, rule_at: usize, glyphs: []GlyphIndex, i: usize, depth: usize, m: [3]Match, input_rest: bool) Error!?usize {
    const bc: usize = try t.int(u16, rule_at);
    const b = rule_at + 2;
    const ic: usize = try t.int(u16, b + 2 * bc);
    if (ic == 0) return null;
    const in = b + 2 * bc + 2;
    const listed = if (input_rest) ic - 1 else ic;
    const la = in + 2 * listed;
    const lc: usize = try t.int(u16, la);
    const l = la + 2;
    const records = l + 2 * lc;
    if (i + ic > glyphs.len or bc > i or i + ic + lc > glyphs.len) return null;
    const skip = @intFromBool(input_rest);
    for (0..listed) |k| if (!try m[1].is(t, in + 2 * k, glyphs[i + skip + k])) return null;
    for (0..bc) |k| if (!try m[0].is(t, b + 2 * k, glyphs[i - 1 - k])) return null;
    for (0..lc) |k| if (!try m[2].is(t, l + 2 * k, glyphs[i + ic + k])) return null;
    try applyRecords(t, records + 2, try t.int(u16, records), glyphs, i, ic, depth);
    return i + ic;
}

fn chainByGlyphs(t: Reader, at: usize, glyphs: []GlyphIndex, i: usize, depth: usize) Error!?usize {
    const index = try coverageIndex(t, at + try t.int(u16, at + 2), glyphs[i]) orelse return null;
    return ruleSet(t, at, at + 6, try t.int(u16, at + 4), index, glyphs, i, depth, .{ .glyphs, .glyphs, .glyphs });
}

fn chainByClasses(t: Reader, at: usize, glyphs: []GlyphIndex, i: usize, depth: usize) Error!?usize {
    _ = try coverageIndex(t, at + try t.int(u16, at + 2), glyphs[i]) orelse return null;
    var m: [3]Match = undefined;
    for (&m, 0..) |*c, k| c.* = .{ .classes = try classDef(t, at, at + 4 + 2 * k) };
    const class = m[1].classes.classOf(glyphs[i]);
    return ruleSet(t, at, at + 12, try t.int(u16, at + 10), class, glyphs, i, depth, m);
}

/// The first rule of set `index` of the sets listed at `sets` that matches.
fn ruleSet(t: Reader, at: usize, sets: usize, count: u16, index: u32, glyphs: []GlyphIndex, i: usize, depth: usize, m: [3]Match) Error!?usize {
    if (index >= count) return null;
    const offset = try t.int(u16, sets + 2 * @as(usize, index));
    if (offset == 0) return null;
    const set = at + offset;
    for (0..try t.int(u16, set)) |r| {
        if (try rule(t, set + try t.int(u16, set + 2 + 2 * r), glyphs, i, depth, m, true)) |end| return end;
    }
    return null;
}

fn chainByCoverages(t: Reader, at: usize, glyphs: []GlyphIndex, i: usize, depth: usize) Error!?usize {
    const m: Match = .{ .coverages = at };
    return rule(t, at + 2, glyphs, i, depth, .{ m, m, m }, false);
}

/// Applies the `count` lookup records at `records` to the input of `ic`
/// glyphs at `glyphs[i]`, in their order.
fn applyRecords(t: Reader, records: usize, count: u16, glyphs: []GlyphIndex, i: usize, ic: usize, depth: usize) Error!void {
    if (depth + 1 >= max_depth) return;
    for (0..count) |r| {
        const seq = try t.int(u16, records + 4 * r);
        if (seq >= ic) continue;
        const nested = lookupAt(t, try t.int(u16, records + 4 * r + 2)) catch continue;
        _ = applyAt(t, nested, glyphs, i + seq, depth + 1) catch {};
    }
}

/// The class definition whose offset from `at` is at `field`; class 0 for
/// every glyph where the offset is 0.
fn classDef(t: Reader, at: usize, field: usize) Error!ClassDef {
    const offset = try t.int(u16, field);
    if (offset == 0) return .{ .table_data = &empty_class_def };
    if (at + offset > t.data.len) return error.EndOfStream;
    const c: ClassDef = .{ .table_data = t.data[at + offset ..] };
    if (!c.isWhole()) return error.EndOfStream;
    return c;
}

/// Format 2 with no ranges.
const empty_class_def = [4]u8{ 0, 2, 0, 0 };

/// `glyph`'s index in the coverage at `at`, checked to be within `t`.
pub fn coverageIndex(t: Reader, at: usize, glyph: GlyphIndex) Error!?u32 {
    if (at > t.data.len) return error.EndOfStream;
    const coverage: Coverage = .{ .table_data = t.data[at..] };
    if (!coverage.isWhole()) return error.EndOfStream;
    return coverage.index(glyph);
}
