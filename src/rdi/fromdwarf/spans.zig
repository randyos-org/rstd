//! Lines as spans of code: a line program's rows in the order of
//! addresses, inlined code folded to the line that calls it, and the
//! sequences of a line table.

const std = @import("std");
const bytes = @import("../../bytes.zig");
const line = @import("../../dwarf/line.zig");

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

/// Code of one line (0 for code of none). Files are by the unit's index.
pub const Span = struct {
    min: u64,
    max: u64,
    file: u32,
    line: u32,

    fn before(_: void, a: Span, b: Span) bool {
        return a.min < b.min;
    }

    fn continues(b: Span, a: Span) bool {
        return a.max == b.min and a.file == b.file and a.line == b.line;
    }
};

/// Code whose line is another's: an inline site's, at its call.
pub const Cover = struct {
    range: Range,
    file: u32,
    line: u32,

    pub fn before(_: void, a: Cover, b: Cover) bool {
        return a.range.min < b.range.min;
    }
};

/// The spans of the sequences of `rows` that `voff_of` gives an offset
/// (null drops a sequence, of code that is gone), sorted.
pub fn fromRows(arena: Allocator, rows: []const line.Row, ctx: anytype, comptime voff_of: fn (@TypeOf(ctx), u64) ?u64) Allocator.Error![]Span {
    var out: std.ArrayList(Span) = .empty;
    var i: usize = 0;
    while (i < rows.len) {
        const first = i;
        while (i < rows.len and !rows[i].end_sequence) i += 1;
        // rows after the last end belong to no sequence
        if (i == rows.len) break;
        const seq = rows[first .. i + 1];
        i += 1;
        const base = seq[0].address;
        const voff = voff_of(ctx, base) orelse continue;
        for (seq[0 .. seq.len - 1], seq[1..]) |r, next| {
            if (next.address <= r.address or r.address < base) continue;
            const min = voff + (r.address - base);
            const max = voff + (next.address - base);
            try out.append(arena, .{ .min = min, .max = max, .file = r.file, .line = r.line });
        }
    }
    std.sort.block(Span, out.items, {}, Span.before);
    // sequences that overlap would give one address two lines
    var kept: usize = 0;
    for (out.items) |s| {
        var t = s;
        if (kept > 0) t.min = @max(t.min, out.items[kept - 1].max);
        if (t.min >= t.max) continue;
        out.items[kept] = t;
        kept += 1;
    }
    return out.items[0..kept];
}

/// `spans` within `range`, with the lines of `covers`, which are sorted,
/// in place of their own, joined where they go on with the same line, put
/// after `out`. Code of no line goes on with the line before it, as compilers
/// write it for CodeView; that is only known once inlined code is folded.
pub fn fold(arena: Allocator, out: *std.ArrayList(Span), spans: []const Span, range: Range, covers: []const Cover) Allocator.Error!void {
    var ci: usize = 0;
    var si = std.sort.partitionPoint(Span, spans, range.min, struct {
        fn ends(min: u64, s: Span) bool {
            return s.max <= min;
        }
    }.ends);
    while (si < spans.len and spans[si].min < range.max) : (si += 1) {
        const s = spans[si];
        var at = @max(s.min, range.min);
        const max = @min(s.max, range.max);
        while (at < max) {
            while (ci < covers.len and covers[ci].range.max <= at) ci += 1;
            var part: Span = .{ .min = at, .max = max, .file = s.file, .line = s.line };
            if (ci < covers.len and covers[ci].range.min < max) {
                const cover = covers[ci];
                if (cover.range.min <= at) {
                    part.max = @min(max, cover.range.max);
                    part.file = cover.file;
                    part.line = cover.line;
                } else part.max = cover.range.min;
            }
            at = part.max;
            if (part.line == 0) {
                const last = if (out.items.len != 0) out.items[out.items.len - 1] else continue;
                if (last.max != part.min) continue;
                part.file = last.file;
                part.line = last.line;
            }
            if (out.items.len != 0 and part.continues(out.items[out.items.len - 1])) {
                out.items[out.items.len - 1].max = part.max;
            } else try out.append(arena, part);
        }
    }
}

/// The spans from the start of `spans` that make a sequence: one file,
/// with no hole between them.
pub fn sequenceLen(spans: []const Span) usize {
    var n: usize = 1;
    while (n < spans.len and spans[n].file == spans[0].file and spans[n].min == spans[n - 1].max) n += 1;
    return n;
}

fn row(address: u64, file: u32, ln: u32) line.Row {
    return .{ .address = address, .file = file, .line = ln, .column = 0, .is_stmt = true, .end_sequence = false };
}

fn lastRow(address: u64) line.Row {
    return .{ .address = address, .file = 1, .line = 1, .column = 0, .is_stmt = true, .end_sequence = true };
}

fn belowOne(_: void, address: u64) ?u64 {
    return if (address == 0) null else address - 0x1000;
}

test "rdi fromdwarf: rows to spans, folded at calls" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rows = [_]line.Row{
        row(0x2000, 1, 7), lastRow(0x2010), // later code first
        row(0, 1, 3),      lastRow(0x20), // dropped code
        row(0x1000, 1, 1), row(0x1004, 1, 2),
        row(0x1004, 1, 3), row(0x1008, 1, 0),
        row(0x100c, 2, 9), row(0x1014, 1, 4),
        lastRow(0x1020),
    };
    const spans = try fromRows(arena, &rows, {}, belowOne);
    try std.testing.expectEqualSlices(Span, &.{
        .{ .min = 0, .max = 4, .file = 1, .line = 1 },
        .{ .min = 4, .max = 8, .file = 1, .line = 3 },
        .{ .min = 8, .max = 0xc, .file = 1, .line = 0 },
        .{ .min = 0xc, .max = 0x14, .file = 2, .line = 9 },
        .{ .min = 0x14, .max = 0x20, .file = 1, .line = 4 },
        .{ .min = 0x1000, .max = 0x1010, .file = 1, .line = 7 },
    }, spans);

    const covers = [_]Cover{ .{ .range = .{ .min = 0xa, .max = 0x12 }, .file = 1, .line = 3 }, .{ .range = .{ .min = 0x16, .max = 0x18 }, .file = 1, .line = 5 } };
    var out: std.ArrayList(Span) = .empty;
    try fold(arena, &out, spans, .{ .min = 2, .max = 0x1004 }, &covers);
    try std.testing.expectEqualSlices(Span, &.{
        .{ .min = 2, .max = 4, .file = 1, .line = 1 },
        .{ .min = 4, .max = 0x12, .file = 1, .line = 3 },
        .{ .min = 0x12, .max = 0x14, .file = 2, .line = 9 },
        .{ .min = 0x14, .max = 0x16, .file = 1, .line = 4 },
        .{ .min = 0x16, .max = 0x18, .file = 1, .line = 5 },
        .{ .min = 0x18, .max = 0x20, .file = 1, .line = 4 },
        .{ .min = 0x1000, .max = 0x1004, .file = 1, .line = 7 },
    }, out.items);
    try std.testing.expectEqual(@as(usize, 2), sequenceLen(out.items));
    try std.testing.expectEqual(@as(usize, 3), sequenceLen(out.items[3..]));
}
