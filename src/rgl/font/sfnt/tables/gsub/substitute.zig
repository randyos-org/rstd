//! Substitutions at one place in a string of glyphs, as HarfBuzz applies
//! them (`hb-ot-layout-gsubgpos.hh`, `hb-ot-layout-gsub-table.hh`): single
//! (type 1, both formats), multiple (type 2), alternate (type 3, the first
//! alternate), ligature (type 4) and chained contexts (type 6, the three
//! formats), alone or as extensions (type 7). Lookup flags are passed over, as
//! `GsubTable.ligate` does; a lookup of another type does nothing.

const rstd = @import("rstd");
const Buffer = rstd.rgl.font.sfnt.tables.GsubTable.Plan.Buffer;
const ClassDef = @import("../gpos/ClassDef.zig");
const Coverage = @import("../gpos/Coverage.zig");
const Reader = @import("../Reader.zig");
const GlyphIndex = rstd.rgl.font.sfnt.types.GlyphIndex;

pub const Error = Reader.Error;

/// How deep lookups nest in contexts; HarfBuzz allows 64, which a font
/// made to be slow could make take far longer.
pub const max_depth = 8;

/// Applies the lookup at `lookup`, an offset in `t`, to `buf.glyphs[i]`: the
/// place after what its first subtable that applies there took, or null
/// where none applies.
pub fn applyAt(t: Reader, lookup: usize, buf: *Buffer, i: usize, depth: usize) Error!?usize {
    const kind = try t.int(u16, lookup);
    for (0..try t.int(u16, lookup + 4)) |s| {
        var at = lookup + try t.int(u16, lookup + 6 + 2 * s);
        var k = kind;
        if (kind == 7) {
            k = try t.int(u16, at + 2);
            at += try t.int(u32, at + 4);
        }
        if (try applySubtable(t, k, at, buf, i, depth)) |end| return end;
    }
    return null;
}

/// Applies the subtable at `at` of type `kind`, an extension's the type it
/// holds, to `buf.glyphs[i]`: the place after what it took, or null where it
/// does not apply.
pub fn applySubtable(t: Reader, kind: u16, at: usize, buf: *Buffer, i: usize, depth: usize) Error!?usize {
    switch (kind) {
        1 => if (try single(t, at, buf.glyphs[i])) |g| {
            buf.glyphs[i] = g;
            return i + 1;
        },
        2 => {
            var gs: [max_sequence]GlyphIndex = undefined;
            if (try sequenceOf(t, at, buf.glyphs[i], &gs)) |seq| if (buf.split(i, seq)) return i + seq.len;
        },
        3 => if (try alternate(t, at, buf.glyphs[i])) |g| {
            buf.glyphs[i] = g;
            return i + 1;
        },
        4 => if (try ligatureAt(t, at, buf.glyphs[i..])) |l| {
            buf.ligate(i, l.count, l.glyph);
            return i + 1;
        },
        6 => return chain(t, at, buf, i, depth),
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

/// The longest sequence a multiple substitution is followed for.
pub const max_sequence = 32;

/// The glyphs the multiple substitution subtable at `at` replaces `glyph`
/// with, in `out`; null where it does not, or with more than `out` holds.
fn sequenceOf(t: Reader, at: usize, glyph: GlyphIndex, out: *[max_sequence]GlyphIndex) Error!?[]const GlyphIndex {
    if (try t.int(u16, at) != 1) return null;
    const index = try coverageIndex(t, at + try t.int(u16, at + 2), glyph) orelse return null;
    if (index >= try t.int(u16, at + 4)) return null;
    const seq = at + try t.int(u16, at + 6 + 2 * @as(usize, index));
    const n = try t.int(u16, seq);
    if (n == 0 or n > out.len) return null;
    for (out[0..n], 0..) |*g, k| g.* = @fromBackingInt(try t.int(u16, seq + 2 + 2 * k));
    return out[0..n];
}

/// The first alternate of `glyph` in the alternate substitution subtable
/// at `at`, which HarfBuzz picks for a feature turned on.
pub fn alternate(t: Reader, at: usize, glyph: GlyphIndex) Error!?GlyphIndex {
    if (try t.int(u16, at) != 1) return null;
    return firstAlternate(t, at, try coverageIndex(t, at + try t.int(u16, at + 2), glyph) orelse return null);
}

/// The first alternate of the set `index` of the alternate substitution
/// subtable at `at`, of format 1.
pub fn firstAlternate(t: Reader, at: usize, index: u32) Error!?GlyphIndex {
    if (index >= try t.int(u16, at + 4)) return null;
    const set = at + try t.int(u16, at + 6 + 2 * @as(usize, index));
    if (try t.int(u16, set) == 0) return null;
    return @fromBackingInt(try t.int(u16, set + 2));
}

pub const Ligature = struct { glyph: GlyphIndex, count: usize };

/// The first ligature of the ligature substitution subtable at `at` that
/// `glyphs` begin with.
pub fn ligatureAt(t: Reader, at: usize, glyphs: []const GlyphIndex) Error!?Ligature {
    if (glyphs.len == 0 or try t.int(u16, at) != 1) return null;
    const index = try coverageIndex(t, at + try t.int(u16, at + 2), glyphs[0]) orelse return null;
    if (index >= try t.int(u16, at + 4)) return null;
    const set = at + try t.int(u16, at + 6 + 2 * @as(usize, index));
    next: for (0..try t.int(u16, set)) |i| {
        const ligature = set + try t.int(u16, set + 2 + 2 * i);
        const count: usize = try t.int(u16, ligature + 2);
        if (count == 0 or count > glyphs.len) continue;
        for (glyphs[1..count], 0..) |g, k| {
            if (try t.int(u16, ligature + 4 + 2 * k) != @backingInt(g)) continue :next;
        }
        return .{ .glyph = @fromBackingInt(try t.int(u16, ligature)), .count = count };
    }
    return null;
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

/// Where the chained context subtable at `at` matches at `buf.glyphs[i]`, its
/// nested lookups applied, the place after its input; else null.
fn chain(t: Reader, at: usize, buf: *Buffer, i: usize, depth: usize) Error!?usize {
    return switch (try t.int(u16, at)) {
        1 => chainByGlyphs(t, at, buf, i, depth),
        2 => chainByClasses(t, at, buf, i, depth),
        3 => chainByCoverages(t, at, buf, i, depth),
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
fn rule(t: Reader, rule_at: usize, buf: *Buffer, i: usize, depth: usize, m: [3]Match, input_rest: bool) Error!?usize {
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
    if (i + ic > buf.glyphs.len or bc > i or i + ic + lc > buf.glyphs.len) return null;
    const skip = @intFromBool(input_rest);
    for (0..listed) |k| if (!try m[1].is(t, in + 2 * k, buf.glyphs[i + skip + k])) return null;
    for (0..bc) |k| if (!try m[0].is(t, b + 2 * k, buf.glyphs[i - 1 - k])) return null;
    for (0..lc) |k| if (!try m[2].is(t, l + 2 * k, buf.glyphs[i + ic + k])) return null;
    return try applyRecords(t, records + 2, try t.int(u16, records), buf, i, ic, depth);
}

fn chainByGlyphs(t: Reader, at: usize, buf: *Buffer, i: usize, depth: usize) Error!?usize {
    const index = try coverageIndex(t, at + try t.int(u16, at + 2), buf.glyphs[i]) orelse return null;
    return ruleSet(t, at, at + 6, try t.int(u16, at + 4), index, buf, i, depth, .{ .glyphs, .glyphs, .glyphs });
}

fn chainByClasses(t: Reader, at: usize, buf: *Buffer, i: usize, depth: usize) Error!?usize {
    _ = try coverageIndex(t, at + try t.int(u16, at + 2), buf.glyphs[i]) orelse return null;
    var m: [3]Match = undefined;
    for (&m, 0..) |*c, k| c.* = .{ .classes = try classDef(t, at, at + 4 + 2 * k) };
    const class = m[1].classes.classOf(buf.glyphs[i]);
    return ruleSet(t, at, at + 12, try t.int(u16, at + 10), class, buf, i, depth, m);
}

/// The first rule of set `index` of the sets listed at `sets` that matches.
fn ruleSet(t: Reader, at: usize, sets: usize, count: u16, index: u32, buf: *Buffer, i: usize, depth: usize, m: [3]Match) Error!?usize {
    if (index >= count) return null;
    const offset = try t.int(u16, sets + 2 * @as(usize, index));
    if (offset == 0) return null;
    const set = at + offset;
    for (0..try t.int(u16, set)) |r| {
        if (try rule(t, set + try t.int(u16, set + 2 + 2 * r), buf, i, depth, m, true)) |end| return end;
    }
    return null;
}

fn chainByCoverages(t: Reader, at: usize, buf: *Buffer, i: usize, depth: usize) Error!?usize {
    const m: Match = .{ .coverages = at };
    return rule(t, at + 2, buf, i, depth, .{ m, m, m }, false);
}

/// Applies the `count` lookup records at `records` to the input of `ic`
/// glyphs at `buf.glyphs[i]`, in their order; the place after the input.
fn applyRecords(t: Reader, records: usize, count: u16, buf: *Buffer, i: usize, ic: usize, depth: usize) Error!usize {
    var input: Input = .init(i, ic);
    if (depth + 1 >= max_depth) return input.end;
    for (0..count) |r| {
        const seq = try t.int(u16, records + 4 * r);
        const at = input.of(seq) orelse continue;
        const nested = lookupAt(t, try t.int(u16, records + 4 * r + 2)) catch continue;
        const before = buf.glyphs.len;
        _ = applyAt(t, nested, buf, at, depth + 1) catch {};
        input.resized(seq, before, buf.glyphs.len);
    }
    return input.end;
}

/// Where the glyphs of a context's input are as its lookups change how many
/// there are: a glyph a ligature took leaves the input, the glyphs one is
/// split into join it, and the records count in what is there, as HarfBuzz
/// keeps its match positions (`apply_lookup`).
pub const Input = struct {
    places: [max_input]usize = undefined,
    len: usize,
    /// After the input.
    end: usize,

    /// The longest input followed; a record past it does nothing.
    pub const max_input = 64;

    pub fn init(i: usize, ic: usize) Input {
        var self: Input = .{ .len = @min(ic, max_input), .end = i + ic };
        for (self.places[0..self.len], 0..) |*p, k| p.* = i + k;
        return self;
    }

    /// The place of the input's glyph `seq`; null past the input.
    pub fn of(self: *const Input, seq: u16) ?usize {
        return if (seq < self.len) self.places[seq] else null;
    }

    /// After a lookup at the input's glyph `seq` left `after` glyphs in the
    /// string of `before`.
    pub fn resized(self: *Input, seq: u16, before: usize, after: usize) void {
        if (seq >= self.len or before == after) return;
        if (after > before) return self.grow(seq, after - before);
        const removed = before - after;
        const at = self.places[seq];
        const gone = @min(removed, self.len - seq - 1);
        const rest = self.places[seq + 1 + gone .. self.len];
        for (self.places[seq + 1 ..][0..rest.len], rest) |*p, q| p.* = q - removed;
        self.len -= gone;
        self.end = @max(self.end -| removed, at + 1);
    }

    /// After the glyph `seq` was split into `added` more.
    fn grow(self: *Input, seq: u16, added: usize) void {
        const at = self.places[seq];
        const n = @min(added, max_input - self.len);
        var k = self.len;
        while (k > seq + 1) {
            k -= 1;
            self.places[k + n] = self.places[k] + added;
        }
        for (self.places[seq + 1 ..][0..n], 1..) |*p, j| p.* = at + j;
        self.len += n;
        self.end += added;
    }
};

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
