//! `blas_bench --merge <out.md> <log>...`: merges runs of one configuration by the timing rule (`readme.md`). A row's ratios (`x/ob`)
//! are paired within each run, as the bench takes the contestants' batches in turn: the merge shows their geometric mean over the runs
//! with its 95% interval, `r (lo to hi)`, and marks the row noisy while an interval is wider than ±3% (issue #1396). Rates show each
//! contestant's best run (lowest time in the timed sections). A row with no ratio agrees when two runs' rates are within 3%.
//! Deterministic cells must match. Prints `NOISY` and `MISMATCH` lines for `flyoff.sh`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// A contestant's column header and its name in a ratio's (`x/ob`).
pub const Label = struct { label: []const u8, short: []const u8 };

/// The widest a row's ratio interval may be, relative to its mean, or with
/// no ratio how far apart two runs' rates may be.
const tolerance = 0.03;

/// Student's t at 97.5% for 1 to 10 degrees of freedom.
const t975 = [_]f64{ 12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228 };

const Interval = struct { mean: f64, lo: f64, hi: f64, half: f64 };

/// The geometric mean of `rs`, one ratio a run, with its 95% t interval
/// (`half` its relative half-width); null for fewer than two.
fn interval(rs: []const f64) ?Interval {
    if (rs.len < 2) return null;
    const n: f64 = @floatFromInt(rs.len);
    var sum: f64 = 0;
    for (rs) |r| sum += @log(r);
    const m = sum / n;
    var ss: f64 = 0;
    for (rs) |r| ss += (@log(r) - m) * (@log(r) - m);
    const t = if (rs.len - 1 <= t975.len) t975[rs.len - 2] else 1.96;
    const h = t * @sqrt(ss / (n - 1)) / @sqrt(n);
    return .{ .mean = @exp(m), .lo = @exp(m - h), .hi = @exp(m + h), .half = @exp(h) - 1 };
}

const Table = struct {
    header: []const []const u8,
    sep: []const u8,
    /// the last `<!-- section <name> -->` before it
    section: []const u8,
    keys: std.ArrayList([]const u8) = .empty,
    rows: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    /// `WRONG:` lines printed among its rows (issue #1407)
    notes: std.ArrayList([]const u8) = .empty,
};

/// A check's failure, which the bench prints among a table's rows.
const wrong = "WRONG: ";

const Item = union(enum) { text: []const u8, table: *Table };

pub fn run(io: Io, gpa: Allocator, args: []const [:0]const u8, labels: []const Label) !void {
    if (args.len < 2) {
        std.debug.print("usage: blas_bench --merge <out.md> <log>...\n", .{});
        return error.Usage;
    }
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var runs: std.ArrayList([]const Item) = .empty;
    for (args[1..]) |path| {
        const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20));
        try runs.append(arena, try parse(arena, text, labels));
    }

    var md: std.ArrayList(u8) = .empty;
    var report: std.ArrayList(u8) = .empty;
    for (runs.items[0]) |item| switch (item) {
        .text => |t| try md.print(arena, "{s}\n", .{t}),
        .table => |t| try mergeTable(arena, t, runs.items, labels, &md, &report),
    };
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = args[0], .data = md.items });
    const out = if (report.items.len == 0) "all rows agree\n" else report.items;
    try Io.File.stdout().writeStreamingAll(io, out);
}

fn isRate(h: []const u8, labels: []const Label) bool {
    for (labels) |l| if (std.mem.eql(u8, h, l.label)) return true;
    return false;
}

/// Sections whose cells are times, where the lower of two runs is the better.
const timed = [_][]const u8{ "sparse", "inline", "compensated" };

fn isTimed(section: []const u8) bool {
    for (timed) |s| if (std.mem.eql(u8, s, section)) return true;
    return false;
}

fn isDeterministic(h: []const u8) bool {
    return std.mem.startsWith(u8, h, "rstd-") or std.mem.eql(u8, h, "rstd err") or std.mem.eql(u8, h, "rstd bits");
}

fn cells(arena: Allocator, line: []const u8) ![]const []const u8 {
    const inner = std.mem.trim(u8, std.mem.trim(u8, line, " \t\r"), "|");
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, inner, '|');
    while (it.next()) |c| try list.append(arena, std.mem.trim(u8, c, " \t"));
    return list.items;
}

pub fn parse(arena: Allocator, text: []const u8, labels: []const Label) ![]const Item {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(arena, std.mem.trimEnd(u8, l, "\r"));
    const ls = lines.items;
    var items: std.ArrayList(Item) = .empty;
    var section: []const u8 = "?";
    const mark = "<!-- section ";
    var i: usize = 0;
    while (i < ls.len) {
        const ln = ls[i];
        if (std.mem.startsWith(u8, ln, mark)) section = std.mem.trimEnd(u8, ln[mark.len..], " ->");
        if (std.mem.startsWith(u8, ln, "| ") and i + 1 < ls.len and std.mem.startsWith(u8, ls[i + 1], "| -")) {
            const t = try arena.create(Table);
            t.* = .{ .header = try cells(arena, ln), .sep = ls[i + 1], .section = section };
            const first = firstRate(t.header, labels) orelse t.header.len;
            i += 2;
            while (i < ls.len and (std.mem.startsWith(u8, ls[i], "| ") or std.mem.startsWith(u8, ls[i], wrong))) : (i += 1) {
                if (std.mem.startsWith(u8, ls[i], wrong)) {
                    try t.notes.append(arena, ls[i]);
                    continue;
                }
                const c = try cells(arena, ls[i]);
                const key = try std.mem.join(arena, "|", c[0..@min(first, c.len)]);
                if (!t.rows.contains(key)) try t.keys.append(arena, key);
                try t.rows.put(arena, key, c);
            }
            try items.append(arena, .{ .table = t });
            continue;
        }
        try items.append(arena, .{ .text = ln });
        i += 1;
    }
    return items.items;
}

pub fn firstRate(header: []const []const u8, labels: []const Label) ?usize {
    for (header, 0..) |h, j| if (isRate(h, labels)) return j;
    return null;
}

fn sameHeader(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

/// A rate cell's value; null for `-` and the like.
pub fn num(s: []const u8) ?f64 {
    const v = std.mem.trim(u8, s, " !");
    return std.fmt.parseFloat(f64, v) catch null;
}

fn mergeTable(arena: Allocator, base: *const Table, runs: []const []const Item, labels: []const Label, md: *std.ArrayList(u8), report: *std.ArrayList(u8)) !void {
    const h = base.header;
    try md.print(arena, "| {s} |\n{s}\n", .{ try std.mem.join(arena, " | ", h), base.sep });
    for (base.keys.items) |key| {
        // each run's row of this key in a table of this header
        var cand: std.ArrayList([]const []const u8) = .empty;
        for (runs) |r| for (r) |item| switch (item) {
            .table => |t| if (sameHeader(t.header, h)) if (t.rows.get(key)) |row| if (row.len == h.len) try cand.append(arena, row),
            .text => {},
        };
        for (h, 0..) |name, j| {
            if (!isDeterministic(name)) continue;
            for (cand.items[1..]) |c| if (!std.mem.eql(u8, c[j], cand.items[0][j])) {
                try report.print(arena, "MISMATCH {s} {s}: {s} vs {s}\n", .{ name, key, cand.items[0][j], c[j] });
                break;
            };
        }
        const lower = isTimed(base.section);
        const row = try arena.dupe([]const u8, cand.items[0]);
        // each contestant's best run
        for (h, 0..) |name, j| {
            if (!isRate(name, labels)) continue;
            var top: ?f64 = null;
            for (cand.items) |c| {
                const v = num(c[j]) orelse continue;
                top = if (top) |t| (if (lower) @min(t, v) else @max(t, v)) else v;
            }
            if (top) |t| row[j] = if (lower) try arena.print("{d:.3}", .{t}) else try arena.print("{d:.1}", .{t});
        }
        // ratios `x/ob`, paired within each run, over the runs
        var ratios = false;
        var widest: ?f64 = 0;
        for (h, 0..) |name, j| {
            const slash = std.mem.findScalar(u8, name, '/') orelse continue;
            const nj = column(h, labels, name[0..slash]) orelse continue;
            const dj = column(h, labels, name[slash + 1 ..]) orelse continue;
            var rs: std.ArrayList(f64) = .empty;
            for (cand.items) |c| {
                const x = num(c[nj]) orelse continue;
                const y = num(c[dj]) orelse continue;
                if (x > 0 and y > 0) try rs.append(arena, x / y);
            }
            if (rs.items.len == 0) continue;
            ratios = true;
            if (interval(rs.items)) |iv| {
                row[j] = try arena.print("{d:.2} ({d:.2} to {d:.2})", .{ iv.mean, iv.lo, iv.hi });
                if (widest) |w| widest = @max(w, iv.half);
            } else {
                row[j] = try arena.print("{d:.2}", .{rs.items[0]});
                widest = null;
            }
        }
        // no ratio: the closest pair of runs' rates
        if (!ratios) widest = closestPair(h, cand.items, labels);
        const noisy = if (widest) |w| w > tolerance else true;
        if (noisy) {
            row[0] = try arena.print("{s} (noisy)", .{row[0]});
            if (widest) |w|
                try report.print(arena, "NOISY {s} {s}: {s} {d:.4} over {d} runs\n", .{ base.section, key, if (ratios) "ratio interval ±" else "dev", w, cand.items.len })
            else
                try report.print(arena, "NOISY {s} {s}: {s} n/a over {d} runs\n", .{ base.section, key, if (ratios) "ratio interval ±" else "dev", cand.items.len });
        }
        try md.print(arena, "| {s} |\n", .{try std.mem.join(arena, " | ", row)});
    }
    // every run's `WRONG:` lines, once each, after the rows
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (runs) |r| for (r) |item| switch (item) {
        .table => |t| if (sameHeader(t.header, h) and std.mem.eql(u8, t.section, base.section)) for (t.notes.items) |n| {
            if ((try seen.getOrPut(arena, n)).found_existing) continue;
            // a blank line first, or Markdown reads the note as a row
            try md.print(arena, "{s}{s}\n", .{ if (seen.count() == 1) "\n" else "", n });
        },
        .text => {},
    };
}

/// The largest relative gap of any rate between the two runs closest
/// together; null for fewer than two runs.
fn closestPair(h: []const []const u8, rows: []const []const []const u8, labels: []const Label) ?f64 {
    var best: ?f64 = null;
    for (0..rows.len) |a| for (a + 1..rows.len) |b| {
        var dev: f64 = 0;
        for (h, 0..) |name, j| {
            if (!isRate(name, labels)) continue;
            const x = num(rows[a][j]) orelse continue;
            const y = num(rows[b][j]) orelse continue;
            if (x == 0 or y == 0) continue;
            dev = @max(dev, @abs(x - y) / @max(x, y));
        }
        best = if (best) |v| @min(v, dev) else dev;
    };
    return best;
}

/// The column of the contestant whose short name is `short`.
fn column(header: []const []const u8, labels: []const Label, short: []const u8) ?usize {
    for (labels) |l| if (std.mem.eql(u8, l.short, short)) {
        for (header, 0..) |name, j| if (std.mem.eql(u8, name, l.label)) return j;
    };
    return null;
}

/// `mergeTable` over the first table of each of `logs`; the merged Markdown
/// and the report.
fn testMerge(arena: Allocator, logs: []const []const u8, labels: []const Label) ![2][]const u8 {
    var runs: std.ArrayList([]const Item) = .empty;
    for (logs) |l| try runs.append(arena, try parse(arena, l, labels));
    var table: ?*Table = null;
    for (runs.items[0]) |item| switch (item) {
        .table => |t| if (table == null) {
            table = t;
        },
        .text => {},
    };
    var md: std.ArrayList(u8) = .empty;
    var report: std.ArrayList(u8) = .empty;
    try mergeTable(arena, table.?, runs.items, labels, &md, &report);
    return .{ md.items, report.items };
}

const ob_rstd = [_]Label{ .{ .label = "openblas", .short = "ob" }, .{ .label = "rstd", .short = "rstd" } };
const head = "| p | n | openblas | rstd | rstd/ob | rstd err |\n| - | -: | -: | -: | -: | -: |\n";

test "steady ratios merge to their mean and interval, rates to each contestant's best run" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const r = try testMerge(arena_state.allocator(), &.{
        head ++ "| d | 64 | 10.0 | 20.0 | 2.00 | 1.0 |\n",
        head ++ "| d | 64 | 11.0 | 22.0 | 2.00 | 1.0 |\n",
        head ++ "| d | 64 | 9.0 | 18.0 | 2.00 | 1.0 |\n",
    }, &ob_rstd);
    try std.testing.expectEqualStrings("", r[1]);
    try std.testing.expect(std.mem.find(u8, r[0], "| d | 64 | 11.0 | 22.0 | 2.00 (2.00 to 2.00) | 1.0 |") != null);
}

test "rates drifting together with a steady ratio agree" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    // the rates 20% apart, the ratios 1% apart
    const r = try testMerge(arena_state.allocator(), &.{
        head ++ "| d | 64 | 10.0 | 20.0 | 2.00 | 1.0 |\n",
        head ++ "| d | 64 | 8.0 | 16.0 | 2.00 | 1.0 |\n",
        head ++ "| d | 64 | 9.0 | 18.18 | 2.02 | 1.0 |\n",
    }, &ob_rstd);
    try std.testing.expectEqualStrings("", r[1]);
    try std.testing.expect(std.mem.find(u8, r[0], "| d | 64 | 10.0 | 20.0 | 2.01 (1.98 to 2.04) | 1.0 |") != null);
}

test "ratios apart, or a single run, are noisy" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const apart = try testMerge(arena, &.{ head ++ "| d | 64 | 10.0 | 20.0 | 2.00 | 1.0 |\n", head ++ "| d | 64 | 10.0 | 22.0 | 2.20 | 1.0 |\n" }, &ob_rstd);
    try std.testing.expect(std.mem.startsWith(u8, apart[1], "NOISY ? d|64: ratio interval ±"));
    try std.testing.expect(std.mem.find(u8, apart[0], "| d (noisy) | 64 | 10.0 | 22.0 | 2.10 (") != null);
    const one = try testMerge(arena, &.{head ++ "| d | 64 | 10.0 | 20.0 | 2.00 | 1.0 |\n"}, &ob_rstd);
    try std.testing.expectEqualStrings("NOISY ? d|64: ratio interval ± n/a over 1 runs\n", one[1]);
}

test "a timed section keeps the lower times" {
    const labels = [_]Label{ .{ .label = "inline", .short = "inline" }, .{ .label = "library", .short = "library" } };
    const h = "<!-- section inline -->\n| op | T | n | inline | library | library/inline |\n| -- | - | -: | -: | -: | -: |\n";
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const r = try testMerge(arena_state.allocator(), &.{ h ++ "| gemv | f64 | 4 | 10.0 | 20.0 | 2.00 |\n", h ++ "| gemv | f64 | 4 | 10.2 | 20.4 | 2.00 |\n" }, &labels);
    try std.testing.expectEqualStrings("", r[1]);
    try std.testing.expect(std.mem.find(u8, r[0], "| gemv | f64 | 4 | 10.000 | 20.000 | 2.00 (2.00 to 2.00) |") != null);
}

test "a row with no ratio agrees when two runs' rates are within 3%" {
    const labels = [_]Label{.{ .label = "rstd", .short = "rstd" }};
    const h = "| n | rstd |\n| -: | -: |\n";
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const near = try testMerge(arena, &.{ h ++ "| 64 | 10.0 |\n", h ++ "| 64 | 10.2 |\n" }, &labels);
    try std.testing.expectEqualStrings("", near[1]);
    try std.testing.expect(std.mem.find(u8, near[0], "| 64 | 10.2 |") != null);
    const far = try testMerge(arena, &.{ h ++ "| 64 | 10.0 |\n", h ++ "| 64 | 11.0 |\n" }, &labels);
    try std.testing.expect(std.mem.startsWith(u8, far[1], "NOISY ? 64: dev 0.0909"));
}
