//! Units split between an image and `.dwo` files.

const std = @import("std");
const bins = @import("rstd_test_bins");
const dwarf = @import("../__root__.zig");
const common = @import("common.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const File = dwarf.File;
const testing = std.testing;
const gpa = testing.allocator;

const Split = struct { image: []const u8, dwo: []const u8, whole: []const u8, version: u16 };

const splits = [_]Split{
    .{ .image = bins.split4_image, .dwo = bins.split4_dwo, .whole = bins.whole4_image, .version = 4 },
    .{ .image = bins.split5_image, .dwo = bins.split5_dwo, .whole = bins.whole5_image, .version = 5 },
};

test "dwarf: a split unit takes its skeleton's place" {
    for (splits) |s| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const sections = try common.sectionsOf(s.image);

        const alone: File = try .open(arena, sections);
        try testing.expectEqual(null, common.entry(&alone, TAG.subprogram, "dw_scale"));

        const named = try dwarf.split.skeletons(arena, &sections);
        try testing.expectEqual(@as(usize, 1), named.len);
        try testing.expect(std.mem.endsWith(u8, named[0].name, ".dwo"));
        const dwo: dwarf.Sections = .fromDwo(s.dwo);
        try testing.expect(try dwarf.split.hasUnit(arena, &dwo, named[0].id));
        try testing.expect(!try dwarf.split.hasUnit(arena, &dwo, named[0].id +% 1));

        // the same file twice is used once, and one that is none not at all
        const f: File = try .openSplit(arena, sections, &.{ .fromDwo(s.image), dwo, dwo, .fromDwo("MZ") });
        try testing.expectEqual(alone.units.len, f.units.len);
        try testing.expectEqual(@as(usize, 2), f.sources.len);
        const r = common.entry(&f, TAG.subprogram, "dw_scale") orelse return error.NoFunction;
        const u = &f.units[r.unit];
        try testing.expectEqual(s.version, u.header.encoding.version);
        try testing.expect(u.skeleton != null);
        try testing.expect(std.mem.endsWith(u8, u.rootString(AT.name), "dwarf.c"));
        try testing.expect(u.rootString(AT.comp_dir).len != 0);
        // its code is where the linker put it, and its unit's covers it
        const code = try f.ranges(arena, r);
        const all = try f.ranges(arena, .{ .unit = r.unit, .die = 0 });
        try testing.expectEqual(@as(usize, 1), code.len);
        const inside = for (all) |x| {
            if (x.min <= code[0].min and code[0].max <= x.max) break true;
        } else false;
        try testing.expect(inside);
        // its lines are the image's
        const table = try dwarf.line.ofUnit(arena, &f, r.unit) orelse return error.NoLines;
        const line = for (table.rows) |x| {
            if (x.address == code[0].min) break x.line;
        } else 0;
        const mark = common.markLine("scale_body");
        try testing.expect(line != 0 and line <= mark and line + 2 >= mark);
    }
}

test "dwarf: another build's file is left out" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const f: File = try .openSplit(arena_state.allocator(), try common.sectionsOf(bins.split5_image), &.{.fromDwo(bins.split4_dwo)});
    try testing.expectEqual(@as(usize, 1), f.sources.len);
    try testing.expectEqual(null, common.entry(&f, TAG.subprogram, "dw_scale"));
}

const skeleton_abbrevs = "\x01\x4a\x00\x76\x08\x00\x00" ++ "\x00"; // skeleton unit: dwo_name
const skeletons = unit("\x05\x00\x04\x08\x00\x00\x00\x00" ++ "FIRST..." ++ "\x01a.dwo\x00") ++
    unit("\x05\x00\x04\x08\x00\x00\x00\x00" ++ "SECOND.." ++ "\x01b.dwo\x00");
const split_abbrevs = "\x01\x11\x01\x00\x00" ++ // compile unit
    "\x02\x34\x00\x03\x08\x49\x10\x00\x00" ++ // variable: name, type in any unit
    "\x03\x41\x01\x00\x00" ++ // type unit
    "\x04\x24\x00\x03\x08\x00\x00" ++ // base type: name
    "\x05\x34\x00\x03\x08\x49\x20\x00\x00" ++ // variable: name, type by signature
    "\x00";

fn unit(comptime body: []const u8) []const u8 {
    return &[_]u8{ body.len, 0, 0, 0 } ++ body;
}

/// A file with a unit, then one of a type, then one that refers into the
/// first; `name` is the first's type's.
fn madeDwo(comptime id: []const u8, comptime name: *const [4]u8) dwarf.Sections {
    const first = comptime unit("\x05\x00\x05\x08\x00\x00\x00\x00" ++ id ++ "\x01" ++ "\x04" ++ name ++ "\x00" ++ "\x02v\x00" ++ "\x15\x00\x00\x00" ++ "\x05w\x00TYPE\x00\x00\x00\x00" ++ "\x00");
    const typed = comptime unit("\x05\x00\x06\x08\x00\x00\x00\x00" ++ "TYPE\x00\x00\x00\x00" ++ "\x19\x00\x00\x00" ++ "\x03" ++ "\x04" ++ name ++ "\x00" ++ "\x00");
    return .{ .info = first ++ typed, .abbrev = split_abbrevs };
}

test "dwarf: references and types stay in their own file, a type once" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const f: File = try .openSplit(arena_state.allocator(), .{ .info = skeletons, .abbrev = skeleton_abbrevs }, &.{ madeDwo("SECOND..", "beta"), madeDwo("FIRST...", "alfa"), madeDwo("OTHER...", "none") });
    try testing.expectEqual(@as(usize, 0), f.bad_unit_count);
    // both units, and the one type unit
    try testing.expectEqual(@as(usize, 3), f.units.len);
    try testing.expectEqual(@as(usize, 3), f.sources.len);
    for ([_][]const u8{ "alfa", "beta" }, 0..) |name, i| {
        const u: u32 = @intCast(i);
        const v = f.attrTarget(.{ .unit = u, .die = 2 }, AT.type) orelse return error.NoType;
        try testing.expectEqual(u, v.unit);
        try testing.expectEqualStrings(name, f.name(v));
        const w = f.attrTarget(.{ .unit = u, .die = 3 }, AT.type) orelse return error.NoType;
        try testing.expectEqual(@as(u32, 2), w.unit);
        try testing.expectEqualStrings("beta", f.name(w));
    }
}

test "dwarf: the location lists of a split unit before DWARF 5" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const id = "\xb1\x42\x07"; // GNU_dwo_id, data8
    const f: File = try .openSplit(arena, .{
        .abbrev = "\x01\x11\x00\x11\x01" ++ id ++ "\xb3\x42\x17" ++ "\xb2\x42\x17" ++ "\x00\x00" ++ "\x00",
        .info = comptime unit("\x04\x00\x00\x00\x00\x00\x08" ++ "\x01" ++ common.word(0x100) ++ "IDENTITY" ++ "\x08\x00\x00\x00" ++ "\x10\x00\x00\x00"),
        .addr = common.word(0) ++ common.word(0x1000) ++ common.word(0x1010) ++ common.word(0x2000),
        .ranges = common.word(1) ++ common.word(1) ++ common.word(0x10) ++ common.word(0x20) ++ common.word(0) ++ common.word(0),
    }, &.{.{
        .abbrev = "\x01\x11\x01" ++ id ++ "\x00\x00" ++ "\x02\x34\x00\x02\x17\x55\x17\x00\x00" ++ "\x00",
        .info = comptime unit("\x04\x00\x00\x00\x00\x00\x08" ++ "\x01IDENTITY" ++ "\x02" ++ "\x00\x00\x00\x00" ++ "\x00\x00\x00\x00" ++ "\x00"),
        .loc = "\x02\x00\x01\x01\x00\x50" ++ "\x03\x01\x04\x00\x00\x00\x01\x00\x51" ++ "\x01\x02" ++ "\x04\x02\x00\x00\x00\x08\x00\x00\x00\x01\x00\x52" ++ "\x00",
    }});
    const r: File.Ref = .{ .unit = 0, .die = 1 };
    const list = try dwarf.loclist.read(arena, &f, 0, f.attr(r, AT.location) orelse return error.NoLocation);
    try testing.expectEqualDeep(@as([]const dwarf.loclist.Entry, &.{
        .{ .range = .{ .min = 0x1000, .max = 0x1010 }, .expression = "\x50" },
        .{ .range = .{ .min = 0x1010, .max = 0x1014 }, .expression = "\x51" },
        .{ .range = .{ .min = 0x2002, .max = 0x2008 }, .expression = "\x52" },
    }), list);
    // the ranges are the image's, from the skeleton's base
    try testing.expectEqualDeep(@as([]const File.Range, &.{.{ .min = 0x110, .max = 0x120 }}), try f.ranges(arena, r));
}
