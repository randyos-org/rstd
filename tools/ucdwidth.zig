//! Writes `rstd.vt`'s table of character widths and grapheme classes (the
//! module `rstd_unicode`, `src/vt/unicode/width.zig` reads it) from
//! Unicode's character data in XML (UAX #42, `ucd.nounihan.grouped.xml`):
//! `ucdwidth <xml> <out.zig>`, a step of the build (`build/unicode.zig`).
//!
//! Each code point's width and class follow Windows Terminal's table
//! generator (`ExtractValuesFromUcd` in `src/tools/GraphemeTableGen/Program.cs`,
//! commit 852689ef of microsoft/terminal; MIT, Copyright (c) Microsoft
//! Corporation): East Asian Width W and F wide, A ambiguous, the rest
//! narrow; general categories Mn, Me and Cf no width (a Cf that does not
//! join, GCB=CN, joins as Extend); U+00AD narrow, and Box Drawing and Block
//! Elements narrow. A value is a class (bits 0 to 3; `src/vt/unicode/class.zig`,
//! the module `vt_class`), a width (bits 4 and 5: 0 none, 1 narrow, 2 wide,
//! 3 ambiguous) and bit 6 for a default ignorable code point (DI), which
//! draws nothing.

const std = @import("std");

const Class = @import("vt_class").Class;

const zero: u8 = 0;
const narrow: u8 = 1;
const wide: u8 = 2;
const ambiguous: u8 = 3;
const ignorable: u8 = 1 << 6;
const code_points: usize = 0x110000;

const Error = error{ BadXml, UnknownValue };

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: ucdwidth <ucd.nounihan.grouped.xml> <out.zig>\n", .{});
        std.process.exit(2);
    }
    const xml = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .limited(1 << 26));
    const values = try arena.alloc(u8, code_points);
    @memset(values, value(.other, narrow, false));
    const version = try read(xml, values);
    // U+00AD soft hyphen: narrow, as wcswidth has it
    values[0xad] = value(.control, narrow, values[0xad] & ignorable != 0);
    // Box Drawing and Block Elements: ambiguous, but narrow in terminals
    @memset(values[0x2500..0x25a0], value(.other, narrow, false));
    const source = try write(arena, version, values);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = source });
}

fn value(class: Class, width: u8, di: bool) u8 {
    return @as(u8, @backingInt(class)) | (width << 4) | (if (di) ignorable else 0);
}

/// Fills `values` from the XML's code points; returns its description
/// (`Unicode 18.0.0`).
fn read(xml: []const u8, values: []u8) Error![]const u8 {
    const version = between(xml, "<description>", "</description>") orelse return error.BadXml;
    var group: []const u8 = "";
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, xml, i, '<')) |at| {
        const end = std.mem.findScalarPos(u8, xml, at, '>') orelse return error.BadXml;
        const tag = xml[at .. end + 1];
        i = end + 1;
        if (std.mem.startsWith(u8, tag, "<group ")) {
            group = tag;
        } else if (std.mem.eql(u8, tag, "</group>")) {
            group = "";
        } else if (isCodePoint(tag)) {
            try fill(values, tag, group);
        }
    }
    return version;
}

fn isCodePoint(tag: []const u8) bool {
    for ([_][]const u8{ "<char ", "<reserved ", "<noncharacter ", "<surrogate " }) |p| {
        if (std.mem.startsWith(u8, tag, p)) return true;
    }
    return false;
}

/// One element's code points, its attributes falling back to its group's.
fn fill(values: []u8, tag: []const u8, group: []const u8) Error!void {
    const first, const last = if (attr(tag, "cp")) |cp| .{ try hex(cp), try hex(cp) } else .{
        try hex(attr(tag, "first-cp") orelse return error.BadXml),
        try hex(attr(tag, "last-cp") orelse return error.BadXml),
    };
    if (last < first or last >= code_points) return error.BadXml;
    const get = struct {
        fn get(t: []const u8, g: []const u8, name: []const u8) []const u8 {
            return attr(t, name) orelse attr(g, name) orelse "";
        }
    }.get;
    var class: Class = try clusterBreak(get(tag, group, "GCB"));
    if (std.mem.eql(u8, get(tag, group, "ExtPict"), "Y")) {
        if (class != .other) return error.UnknownValue;
        class = .ext_pic;
    }
    const incb = get(tag, group, "InCB");
    if (std.mem.eql(u8, incb, "Linker")) {
        class = .incb_linker;
    } else if (std.mem.eql(u8, incb, "Consonant")) {
        class = .incb_consonant;
    } else if (!std.mem.eql(u8, incb, "None") and !std.mem.eql(u8, incb, "Extend")) return error.UnknownValue;
    var width = try eastAsian(get(tag, group, "ea"));
    const gc = get(tag, group, "gc");
    if (std.mem.eql(u8, gc, "Cf") and class == .control) {
        // zero-width characters that do not join would need a column of no width
        class = .extend;
        width = zero;
    } else if (std.mem.eql(u8, gc, "Mn") or std.mem.eql(u8, gc, "Me") or std.mem.eql(u8, gc, "Cf")) {
        width = zero;
    }
    const di = std.mem.eql(u8, get(tag, group, "DI"), "Y");
    @memset(values[first .. last + 1], value(class, width, di));
}

fn clusterBreak(gcb: []const u8) Error!Class {
    const map = [_]struct { []const u8, Class }{
        .{ "XX", .other },     .{ "CR", .control },     .{ "LF", .control }, .{ "CN", .control },
        .{ "EX", .extend },    .{ "SM", .extend },      .{ "PP", .prepend }, .{ "ZWJ", .zwj },
        .{ "RI", .ri },        .{ "L", .hangul_l },     .{ "V", .hangul_v }, .{ "T", .hangul_t },
        .{ "LV", .hangul_lv }, .{ "LVT", .hangul_lvt },
    };
    for (map) |m| if (std.mem.eql(u8, gcb, m[0])) return m[1];
    return error.UnknownValue;
}

fn eastAsian(ea: []const u8) Error!u8 {
    const map = [_]struct { []const u8, u8 }{ .{ "N", narrow }, .{ "Na", narrow }, .{ "H", narrow }, .{ "F", wide }, .{ "W", wide }, .{ "A", ambiguous } };
    for (map) |m| if (std.mem.eql(u8, ea, m[0])) return m[1];
    return error.UnknownValue;
}

/// The value of attribute `name` of `tag`, null if it has none.
fn attr(tag: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.findPos(u8, tag, i, name)) |at| {
        i = at + name.len;
        if (at == 0 or tag[at - 1] != ' ' or !std.mem.startsWith(u8, tag[i..], "=\"")) continue;
        const start = i + 2;
        const end = std.mem.findScalarPos(u8, tag, start, '"') orelse return null;
        return tag[start..end];
    }
    return null;
}

fn between(s: []const u8, open: []const u8, close: []const u8) ?[]const u8 {
    const a = (std.mem.find(u8, s, open) orelse return null) + open.len;
    const b = std.mem.findPos(u8, s, a, close) orelse return null;
    return s[a..b];
}

fn hex(s: []const u8) Error!u21 {
    return std.fmt.parseInt(u21, s, 16) catch error.BadXml;
}

/// A two-stage table of `values`, with the block size that makes it smallest.
fn write(arena: std.mem.Allocator, version: []const u8, values: []const u8) ![]const u8 {
    var best_shift: u5 = 0;
    var best_size: usize = std.math.maxInt(usize);
    for (4..10) |s| {
        const shift: u5 = @intCast(s);
        const blocks = try uniqueBlocks(arena, values, shift);
        const size = (code_points >> shift) * 2 + blocks.items.len;
        if (size < best_size) {
            best_size = size;
            best_shift = shift;
        }
    }
    const size = @as(usize, 1) << best_shift;
    const blocks = try uniqueBlocks(arena, values, best_shift);
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print(
        \\//! Generated by rstd's `tools/ucdwidth.zig` from the Unicode Character
        \\//! Database's `ucd.nounihan.grouped.xml`, {s} (`build.zig.zon`'s `ucd`),
        \\//! at each build: not committed, and not edited.
        \\
        \\pub const available = true;
        \\pub const version = "{s}";
        \\pub const shift = {d};
        \\/// Per block of `1 << shift` code points, its block of `values`.
        \\pub const index = [_]u16{{
    , .{ version, version, best_shift });
    for (0..code_points >> best_shift) |b| {
        if (b % 16 == 0) try w.writeAll("\n   ");
        try w.print(" {d},", .{blocks.index[b]});
    }
    try w.writeAll("\n};\npub const values = [_]u8{");
    for (blocks.items, 0..) |v, j| {
        if (j % 32 == 0) try w.writeAll("\n   ");
        try w.print(" {d},", .{v});
    }
    try w.writeAll("\n};\n");
    std.debug.assert(blocks.items.len % size == 0);
    return out.written();
}

const Blocks = struct { index: []u16, items: []const u8 };

fn uniqueBlocks(arena: std.mem.Allocator, values: []const u8, shift: u5) !Blocks {
    const size = @as(usize, 1) << shift;
    const index = try arena.alloc(u16, code_points >> shift);
    var items: std.ArrayList(u8) = .empty;
    var seen: std.StringHashMapUnmanaged(u16) = .empty;
    for (index, 0..) |*slot, b| {
        const block = values[b * size ..][0..size];
        const got = try seen.getOrPut(arena, block);
        if (!got.found_existing) {
            got.value_ptr.* = @intCast(items.items.len >> shift);
            try items.appendSlice(arena, block);
        }
        slot.* = got.value_ptr.*;
    }
    return .{ .index = index, .items = items.items };
}
