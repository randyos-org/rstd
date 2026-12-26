//! A text dump of a parsed RDI file, subset by subset, as the RAD
//! Debugger's `rdi_dump_list_from_parsed` writes it. Ported from
//! `rdi/rdi_local.h` and `rdi/rdi_local.c` at d33d0a49 (MIT; Epic Games
//! Tools), on one thread: the reference's lanes each dump a part of a
//! subset, joined in lane order, which gives this same text.

const std = @import("std");
const format = @import("format.zig");
const local = @import("local.zig");
const records = @import("dump_records.zig");
const parse_ = @import("parse.zig");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Parsed = parse_.Parsed;

pub const DumpError = Allocator.Error || Writer.Error;

/// `RDI_DumpSubset`: the parts of a dump, in the order of their flags.
pub const Subset = enum(u5) {
    data_sections,
    top_level_info,
    binary_sections,
    file_paths,
    source_files,
    line_tables,
    source_line_maps,
    units,
    unit_vmap,
    type_nodes,
    user_defined_types,
    global_variables,
    global_variables_vmap,
    thread_variables,
    local_variables,
    constants,
    procedures,
    scopes,
    scope_vmap,
    inline_sites,
    name_maps,
    namespaces,
    strings,
    /// rstd's own table; nothing for a file without it.
    call_sites,
    /// rstd's own too, of a 32-bit program.
    frames,

    /// `RDI_DumpSubsetFlag_*`.
    pub fn flag(s: Subset) u32 {
        return @as(u32, 1) << @backingInt(s);
    }

    /// `rdi_name_title_from_dump_subset_table`.
    pub fn title(s: Subset) []const u8 {
        return titles[@backingInt(s)];
    }

    /// `rdi_name_lowercase_from_dump_subset_table`.
    pub fn lowercaseName(s: Subset) []const u8 {
        return @tagName(s);
    }
};

/// `RDI_DumpSubsetFlag_All`.
pub const all: u32 = 0xffffffff;

const titles = [_][]const u8{
    "DATA SECTIONS",        "TOP LEVEL INFO",   "BINARY SECTIONS",    "FILE PATHS",
    "SOURCE FILES",         "LINE TABLES",      "SOURCE LINE MAPS",   "UNITS",
    "UNIT VMAP",            "TYPE NODES",       "USER DEFINED TYPES", "GLOBAL VARIABLES",
    "GLOBAL VARIABLE VMAP", "THREAD VARIABLES", "LOCAL VARIABLES",    "CONSTANTS",
    "PROCEDURES",           "SCOPES",           "SCOPE VMAP",         "INLINE SITES",
    "NAME MAPS",            "NAMESPACES",       "STRINGS",            "CALL SITES",
    "FRAMES",
};

/// One subset of the dump in its turn, and the symbol section it shows.
/// The subsets in the reference's order, local variables twice included.
const steps = [_]Subset{
    .data_sections,    .top_level_info,   .binary_sections,    .file_paths,
    .source_files,     .units,            .unit_vmap,          .line_tables,
    .source_line_maps, .type_nodes,       .user_defined_types, .global_variables_vmap,
    .procedures,       .global_variables, .thread_variables,   .local_variables,
    .constants,        .local_variables,  .scopes,             .scope_vmap,
    .inline_sites,     .name_maps,        .namespaces,         .strings,
    .call_sites,       .frames,
};

/// The symbol section a symbol subset shows.
fn symbolSection(comptime s: Subset) format.SectionKind {
    return switch (s) {
        .procedures => .procedures,
        .global_variables => .global_variables,
        .thread_variables => .thread_variables,
        .local_variables => .local_variables,
        .constants => .constants,
        else => .null,
    };
}

/// `rdi_dump_list_from_parsed`: the subsets of `flags` (`Subset.flag`,
/// `all`), each that has any text under its title.
pub fn dump(gpa: Allocator, w: *Writer, p: *const Parsed, flags: u32) DumpError!void {
    var body: Writer.Allocating = .init(gpa);
    defer body.deinit();
    inline for (steps) |step| {
        body.clearRetainingCapacity();
        if (flags & step.flag() != 0) try dumpSubset(gpa, &body.writer, p, step);
        if (body.written().len != 0) {
            try w.print("////////////////////////////////\n//~ {s}\n\n{s}:\n{{", .{ step.title(), step.lowercaseName() });
            try w.writeAll(body.written());
            try w.writeAll("}\n\n");
        }
    }
}

fn dumpSubset(gpa: Allocator, w: *Writer, p: *const Parsed, comptime s: Subset) DumpError!void {
    switch (s) {
        .data_sections => try dataSections(w, p),
        .top_level_info => try topLevelInfo(w, p),
        .binary_sections => try binarySections(w, p),
        .file_paths => try filePaths(w, p),
        .source_files => try sourceFiles(w, p),
        .units => try units(w, p),
        .unit_vmap => try vmap(w, p, .unit_vmap),
        .line_tables => try lineTables(w, p),
        .source_line_maps => try sourceLineMaps(w, p),
        .type_nodes => try records.typeNodes(gpa, w, p),
        .user_defined_types => try records.udts(gpa, w, p),
        .global_variables_vmap => try vmap(w, p, .global_vmap),
        .procedures, .global_variables, .thread_variables, .local_variables, .constants => try records.symbols(gpa, w, p, s, comptime symbolSection(s)),
        .scopes => try records.scopes(w, p),
        .scope_vmap => try vmap(w, p, .scope_vmap),
        .inline_sites => try records.inlineSites(w, p),
        .name_maps => try records.nameMaps(w, p),
        .namespaces => try records.namespaces(gpa, w, p),
        .strings => try records.strings(w, p),
        .call_sites => try records.callSites(w, p),
        .frames => try records.frames(w, p),
    }
}

fn dataSections(w: *Writer, p: *const Parsed) Writer.Error!void {
    for (0..@intCast(p.sections_count)) |idx| {
        const sec = p.section(idx);
        var kind_buf: [64]u8 = undefined;
        var kind_w: Writer = .fixed(&kind_buf);
        try local.writeSectionKind(&kind_w, @fromBackingInt(@as(u32, @truncate(idx))));
        try w.writeAll("  {");
        try local.writeHexAlt(w, sec.off, 10);
        try w.print("  {d: >10}  {d: >10}  ", .{ sec.encoded_size, sec.unpacked_size });
        try local.writePadded(w, &.{kind_w.buffered()}, 24, .left);
        try w.print("}} // data_section[{d}]\n", .{idx});
    }
}

fn topLevelInfo(w: *Writer, p: *const Parsed) Writer.Error!void {
    const tli = p.element(.top_level_info, 0);
    const g = &tli.guid.bytes;
    try w.writeAll("\n  arch:          ");
    try local.writeArch(w, tli.arch);
    try w.print("\n  exe_name:      '{s}'\n", .{p.stringFromIdx(tli.exe_name_string_idx)});
    try w.writeAll("  voff_max:      ");
    try local.writeHexAlt(w, tli.voff_max, 8);
    try w.print("\n  producer_name: '{s}'\n", .{p.stringFromIdx(tli.producer_name_string_idx)});
    // `string_from_guid`: `data1` to `data3` little-endian, then bytes
    try w.print("  guid:          {X:0>8}-{X:0>4}-{X:0>4}-{X:0>2}{X:0>2}-", .{
        std.mem.readInt(u32, g[0..4], .little), std.mem.readInt(u16, g[4..6], .little),
        std.mem.readInt(u16, g[6..8], .little), g[8],
        g[9],
    });
    for (g[10..16]) |b| try w.print("{X:0>2}", .{b});
    try w.writeByte('\n');
}

fn binarySections(w: *Writer, p: *const Parsed) Writer.Error!void {
    try w.print("\n  // {s: <32} {s: <16} {s: <12} {s: <12} {s: <12} {s}\n", .{ "name", "flags", "voff_first", "voff_opl", "foff_first", "foff_opl" });
    const v = p.table(.binary_sections);
    for (0..@intCast(v.len)) |idx| {
        const bs = v.get(idx);
        var flags_buf: [64]u8 = undefined;
        var flags_w: Writer = .fixed(&flags_buf);
        try local.writeFlags(&flags_w, bs.flags, format.BinarySectionFlags.names);
        try w.writeAll("  {  ");
        try local.writePadded(w, &.{ "'", p.stringFromIdx(bs.name_string_idx), "'" }, 32, .right);
        try w.writeByte(' ');
        try local.writePadded(w, &.{ "`", flags_w.buffered(), "`" }, 16, .right);
        try w.print(" 0x{x: <10} 0x{x: <10} 0x{x: <10} 0x{x: <10}  }} // binary_section[{d}]\n", .{ bs.voff_first, bs.voff_opl, bs.foff_first, bs.foff_opl, idx });
    }
}

fn filePaths(w: *Writer, p: *const Parsed) Writer.Error!void {
    try w.writeByte('\n');
    const v = p.table(.file_path_nodes);
    // an index past the table is element 0, the reference's nil
    const at = struct {
        fn f(len: u64, i: u64) u64 {
            return if (i < len) i else 0;
        }
    }.f;
    for (0..@intCast(v.len)) |root| {
        if (v.get(root).parent_path_node != 0) continue;
        var depth: i64 = 1;
        var n: u64 = root;
        // a cycle in a damaged file ends the walk once every node is seen
        var budget = v.len;
        while (n != 0 and budget > 0) : (budget -= 1) {
            const node = v.get(n);
            try local.writeIndent(w, depth * 2);
            const name = p.stringFromIdx(node.name_string_idx);
            if (node.source_file_idx == 0) {
                try w.print("'{s}'{s} // file_path_node[{d}]\n", .{ name, if (node.first_child != 0) ":" else "", n });
            } else {
                try w.print("'{s}': source_file: {d} // file_path_node[{d}]\n", .{ name, node.source_file_idx, n });
            }
            var next: u64 = 0;
            if (node.first_child != 0) {
                try local.writeIndent(w, depth * 2);
                try w.writeAll("{\n");
                next = at(v.len, node.first_child);
                depth += 1;
            } else {
                var up = n;
                var up_budget = v.len;
                while (up != 0 and up != root and up_budget > 0) : (up_budget -= 1) {
                    const un = v.get(up);
                    if (un.next_sibling != 0) {
                        next = at(v.len, un.next_sibling);
                        break;
                    }
                    try local.writeIndent(w, (depth - 1) * 2);
                    try w.writeAll("}\n");
                    up = at(v.len, un.parent_path_node);
                    depth -= 1;
                }
            }
            n = next;
        }
    }
}

/// A source file's checksum: element `idx` of its kind's section, element
/// 0 past its end, nothing for an unknown kind.
fn checksumBytes(p: *const Parsed, kind: format.ChecksumKind, idx: u32) []const u8 {
    return switch (kind) {
        inline .null, .md5, .sha1, .sha256, .timestamp => |k| blk: {
            const sk = comptime format.ChecksumKind.sectionKind(k);
            const t = p.table(sk);
            const size = format.elementSize(sk);
            const i: u64 = if (idx < t.len) idx else 0;
            break :blk t.data[@intCast(i * size)..][0..size];
        },
        _ => "",
    };
}

fn sourceFiles(w: *Writer, p: *const Parsed) Writer.Error!void {
    const v = p.table(.source_files);
    for (0..@intCast(v.len)) |idx| {
        const sf = v.get(idx);
        var sum_buf: [32 * 6]u8 = undefined;
        var sum_w: Writer = .fixed(&sum_buf);
        // `numeric_str8_list_from_data` with radix 16, joined by ", "
        for (checksumBytes(p, sf.checksum_kind, sf.checksum_idx), 0..) |b, i| {
            if (i > 0) try sum_w.writeAll(", ");
            try sum_w.print("0x{x}", .{b});
        }
        try w.print("\n  {{ file_path_node_idx: {d: >4}, source_line_map: {d: >4}, checksum_kind: ", .{ sf.file_path_node_idx, sf.source_line_map_idx });
        try local.writePadded(w, &.{sf.checksum_kind.name() orelse "Null"}, 10, .left);
        try w.writeAll(", checksum_value: ");
        try local.writePadded(w, &.{sum_w.buffered()}, 32, .left);
        try w.writeAll(", path: ");
        try local.writePadded(w, &.{ "'", p.stringFromIdx(sf.normal_full_path_string_idx), "'" }, 64, .right);
        try w.print(" }} // source_file[{d}]", .{idx});
    }
    try w.writeByte('\n');
}

fn units(w: *Writer, p: *const Parsed) Writer.Error!void {
    const v = p.table(.units);
    for (0..@intCast(v.len)) |idx| {
        const u = v.get(idx);
        try w.print("\n  // unit[{d}]\n  {{\n", .{idx});
        try w.print("    unit_name: '{s}'\n", .{p.stringFromIdx(u.unit_name_string_idx)});
        try w.print("    compiler_name: '{s}'\n", .{p.stringFromIdx(u.compiler_name_string_idx)});
        try w.print("    source_file_path: {d}\n", .{u.source_file_path_node});
        try w.print("    object_file_path: {d}\n", .{u.object_file_path_node});
        try w.print("    archive_file_path: {d}\n", .{u.archive_file_path_node});
        try w.print("    build_path: {d}\n", .{u.build_path_node});
        try w.writeAll("    language: ");
        try local.writeLanguage(w, u.language);
        try w.print("\n    line_table_idx: {d}\n", .{u.line_table_idx});
        try w.print("    procedures_idx_range: [{d}, {d})\n", .{ u.procedures_first_idx, u.procedures_first_idx +% u.procedures_count });
        try w.print("    global_variables_idx_range: [{d}, {d})\n", .{ u.global_variables_first_idx, u.global_variables_first_idx +% u.global_variables_count });
        try w.print("    thread_variables_idx_range: [{d}, {d})\n", .{ u.thread_variables_first_idx, u.thread_variables_first_idx +% u.thread_variables_count });
        try w.print("    constants_idx_range: [{d}, {d})\n", .{ u.constants_first_idx, u.constants_first_idx +% u.constants_count });
        try w.writeAll("  }\n");
    }
}

fn vmap(w: *Writer, p: *const Parsed, comptime kind: format.SectionKind) Writer.Error!void {
    try w.writeByte('\n');
    const v = p.table(kind);
    for (0..@intCast(v.len)) |idx| {
        const e = v.get(idx);
        try w.print("  {{0x{x} => {d}}}\n", .{ e.voff, e.idx });
    }
}

fn lineTables(w: *Writer, p: *const Parsed) Writer.Error!void {
    const v = p.table(.line_tables);
    for (0..@intCast(v.len)) |idx| {
        const lt = p.lineTable(v.get(idx));
        try w.print("\n  // line_table[{d}]\n  {{\n", .{idx});
        // the reference reads past a short table; this stops at its end
        for (0..@intCast(@min(lt.count, lt.lines.len))) |i| {
            const line = lt.lines.get(i);
            try w.print("    {{ [0x{x:0>8}, 0x{x:0>8}) file: {d}, line: {d}", .{ lt.voffs.get(i), lt.voffs.get(i + 1), line.file_idx, line.line_num });
            if (i < lt.col_count) {
                const col = lt.cols.get(i);
                try w.print(", columns: [{d}, {d})", .{ col.col_first, col.col_opl });
            }
            try w.writeAll(" }\n");
        }
        try w.writeAll("  }\n");
    }
}

fn sourceLineMaps(w: *Writer, p: *const Parsed) Writer.Error!void {
    const v = p.table(.source_line_maps);
    for (0..@intCast(v.len)) |idx| {
        const map = p.sourceLineMap(v.get(idx));
        try w.print("\n  // source_line_map[{d}]\n  {{\n", .{idx});
        for (0..@intCast(@min(map.count, map.nums.len))) |i| {
            const lo: u64 = map.ranges.get(i);
            const hi: u64 = @min(map.ranges.get(i + 1), map.voff_count);
            try w.print("    {d}: (", .{map.nums.get(i)});
            var j = lo;
            while (j < hi) : (j += 1) {
                if (j > lo) try w.writeAll(", ");
                try local.writeHexAlt(w, map.voffs.get(j), 0);
            }
            try w.writeAll(")\n");
        }
        try w.writeAll("  }\n");
    }
}
