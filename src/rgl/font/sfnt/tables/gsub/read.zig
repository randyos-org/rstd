//! A `Plan` read from its table: the lookups of its features in the order
//! of the lookup list, each subtable with the glyphs it may start at, single
//! and alternate substitutions as maps (those a context names as well), and chained
//! contexts of format 3 with their coverages as sets, each read once
//! however many subtables share it.

const std = @import("std");
const rstd = @import("rstd");
const features = @import("features.zig");
const Coverage = @import("../gpos/Coverage.zig");
const GsubTable = rstd.rgl.font.sfnt.tables.GsubTable;
const Glyphs = @import("Glyphs.zig");
const Plan = rstd.rgl.font.sfnt.tables.GsubTable.Plan;
const Reader = @import("../Reader.zig");
const substitute = @import("substitute.zig");

const Allocator = std.mem.Allocator;
const Error = Glyphs.Error;

/// `Plan.init`
pub fn plan(gpa: Allocator, gsub: GsubTable, tags: []const [4]u8) Allocator.Error!Plan {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const t = gsub.table;
    var indices: std.bit_set.Dynamic = try .initEmpty(a, 1 << 16);
    features.collect(t, tags, &indices) catch {};

    var r: Reading = .{ .a = a, .t = t };
    var lookups: std.ArrayList(Plan.Lookup) = .empty;
    var it = indices.iterator(.{});
    while (it.next()) |index| {
        const l = r.lookup(@intCast(index)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.EndOfStream => continue,
        } orelse continue;
        try lookups.append(a, l);
    }
    return .{ .arena = arena.state, .table = t, .lookups = lookups.items, .coverages = r.coverages.items, .singles = r.singles };
}

const Reading = struct {
    a: Allocator,
    t: Reader,
    coverages: std.ArrayList(Glyphs) = .empty,
    /// The offsets of `coverages`' tables to their indices.
    covered: std.AutoHashMapUnmanaged(usize, u16) = .empty,
    singles: std.AutoHashMapUnmanaged(u16, Plan.Single) = .empty,

    /// The lookup `index`; null for one with a subtable of a type not kept,
    /// or that starts at no glyph.
    fn lookup(self: *Reading, index: u16) Error!?Plan.Lookup {
        const t = self.t;
        const at = try substitute.lookupAt(t, index);
        const subs = try subtablesOf(self.a, t, at) orelse return null;
        var subtables: std.ArrayList(Plan.Subtable) = .empty;
        var firsts: std.ArrayList(usize) = .empty;
        var singles = true;
        for (subs) |s| {
            if (!isSingle(s.kind)) singles = false;
            const first = try firstCoverage(t, s.kind, s.at) orelse continue;
            try firsts.append(self.a, first);
            var st: Plan.Subtable = .{ .kind = s.kind, .at = s.at, .starts = try .ofCoverages(self.a, t, &.{first}) };
            if (s.kind == 6 and try t.int(u16, s.at) == 3) st.chain = try self.chain(s.at);
            try subtables.append(self.a, st);
        }
        const starts: Glyphs = try .ofCoverages(self.a, t, firsts.items);
        if (starts.bits.bit_length == 0) return null;
        if (singles) return .{ .starts = starts, .single = try singleOf(self.a, t, subs) };
        return .{ .starts = starts, .subtables = subtables.items };
    }

    /// The chained context of format 3 at `at`.
    fn chain(self: *Reading, at: usize) Error!Plan.Chain {
        const t = self.t;
        var sequences: [3][]u16 = undefined;
        var field = at + 2;
        for (&sequences) |*seq| {
            const n = try t.int(u16, field);
            seq.* = try self.a.alloc(u16, n);
            for (seq.*, 0..) |*c, k| c.* = try self.coverage(at + try t.int(u16, field + 2 + 2 * k));
            field += 2 + 2 * @as(usize, n);
        }
        const records = try self.a.alloc(Plan.Record, try t.int(u16, field));
        for (records, 0..) |*r, k| {
            r.* = .{ .seq = try t.int(u16, field + 2 + 4 * k), .lookup = try t.int(u16, field + 4 + 4 * k) };
            try self.nestedSingle(r.lookup);
        }
        return .{ .backtrack = sequences[0], .input = sequences[1], .lookahead = sequences[2], .records = records };
    }

    /// The index in `coverages` of the coverage at `at`.
    fn coverage(self: *Reading, at: usize) Error!u16 {
        if (self.covered.get(at)) |i| return i;
        if (self.coverages.items.len >= std.math.maxInt(u16)) return error.EndOfStream;
        const i: u16 = @intCast(self.coverages.items.len);
        try self.coverages.append(self.a, try .ofCoverages(self.a, self.t, &.{at}));
        try self.covered.put(self.a, at, i);
        return i;
    }

    /// The lookup `index` in `singles`, where it is a single or alternate
    /// substitution.
    fn nestedSingle(self: *Reading, index: u16) Error!void {
        if (self.singles.contains(index)) return;
        const at = substitute.lookupAt(self.t, index) catch return;
        const subs = try subtablesOf(self.a, self.t, at) orelse return;
        for (subs) |s| if (!isSingle(s.kind)) return;
        try self.singles.put(self.a, index, try singleOf(self.a, self.t, subs));
    }
};

fn isSingle(kind: u16) bool {
    return kind == 1 or kind == 3;
}

const At = struct { kind: u16, at: usize };

/// The subtables of the lookup at `at`, an extension's the one it holds;
/// null for one with a type not kept.
fn subtablesOf(a: Allocator, t: Reader, at: usize) Error!?[]const At {
    const kind = try t.int(u16, at);
    const out = try a.alloc(At, try t.int(u16, at + 4));
    for (out, 0..) |*o, s| {
        o.* = .{ .kind = kind, .at = at + try t.int(u16, at + 6 + 2 * s) };
        if (kind == 7) {
            o.kind = try t.int(u16, o.at + 2);
            o.at += try t.int(u32, o.at + 4);
        }
        switch (o.kind) {
            1, 2, 3, 4, 6 => {},
            else => return null,
        }
    }
    return out;
}

/// The coverage of the first glyph of a subtable at `at` of type `kind`;
/// null for one that starts at none.
fn firstCoverage(t: Reader, kind: u16, at: usize) Reader.Error!?usize {
    if (kind != 6) return at + try t.int(u16, at + 2);
    return switch (try t.int(u16, at)) {
        1, 2 => at + try t.int(u16, at + 2),
        3 => {
            const bc: usize = try t.int(u16, at + 2);
            if (try t.int(u16, at + 4 + 2 * bc) == 0) return null;
            return at + try t.int(u16, at + 6 + 2 * bc);
        },
        else => null,
    };
}

/// What the single and alternate substitution subtables `subs` replace
/// glyphs with, an alternate one by its first alternate; the first that
/// covers a glyph gives its replacement.
fn singleOf(a: Allocator, t: Reader, subs: []const At) Error!Plan.Single {
    var out: Plan.Single = .empty;
    for (subs) |s| {
        const format = try t.int(u16, s.at);
        if (format != 1 and (format != 2 or s.kind == 3)) continue;
        const covered = s.at + try t.int(u16, s.at + 2);
        if (covered > t.data.len) return error.EndOfStream;
        const c: Coverage = .{ .table_data = t.data[covered..] };
        if (!c.isWhole()) return error.EndOfStream;
        const n: usize = switch (c.format()) {
            1 => c.glyphCount(),
            2 => c.rangeCount(),
            else => 0,
        };
        for (0..n) |i| {
            var first: u32 = undefined;
            var last: u32 = undefined;
            var index: u32 = undefined;
            if (c.format() == 1) {
                first = @backingInt(c.getGlyph(i));
                last = first;
                index = @intCast(i);
            } else {
                const r = c.getRangeRecord(i);
                first = r.start_glyph_id;
                last = r.end_glyph_id;
                index = r.start_coverage_index;
            }
            var g = first;
            while (g <= last) : ({
                g += 1;
                index += 1;
            }) {
                const to: u16 = if (s.kind == 3)
                    @backingInt(try substitute.firstAlternate(t, s.at, index) orelse continue)
                else if (format == 1)
                    @as(u16, @intCast(g)) +% @as(u16, @bitCast(try t.int(i16, s.at + 4)))
                else if (index < try t.int(u16, s.at + 4)) try t.int(u16, s.at + 6 + 2 * @as(usize, index)) else continue;
                const e = try out.getOrPut(a, @intCast(g));
                if (!e.found_existing) e.value_ptr.* = to;
            }
        }
    }
    return out;
}
