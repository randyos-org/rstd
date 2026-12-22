//! A unit's header (names, compiler, language, address ranges) and its
//! main line table. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "convert unit
//! header info" up to "build per-inline-site line tables") at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const model = @import("../../make/model.zig");
const building = @import("../../make/building.zig");
const params = @import("params.zig");
const helpers = @import("helpers.zig");
const canonical = @import("canonical.zig");
const c13_info = @import("c13_info.zig");
const src_files = @import("src_files.zig");

const Allocator = std.mem.Allocator;

/// The unit's name: its object's name past the last slash.
fn unitName(obj_name: []const u8) []const u8 {
    const past = helpers.skipLastSlash(obj_name);
    return if (past.len != 0) past else obj_name;
}

/// The object's path, empty for the linker's and for imports.
fn objectFile(obj_name: []const u8) []const u8 {
    const import = "Import:";
    // the reference's right-side sloppy match compares the shorter length
    const n = @min(obj_name.len, import.len);
    if (std.mem.eql(u8, obj_name, "* Linker *") or std.mem.eql(u8, obj_name[0..n], import[0..n])) return "";
    return obj_name;
}

/// The main line table of a unit: a sequence for each line block whose
/// file is a source file, pushed into `line_tables`. Null for a unit with
/// none.
pub fn mainLineTable(
    arena: Allocator,
    line_tables: *model.LineTableChunkList,
    info: *const c13_info.C13Info,
    map: *const src_files.Map,
) Allocator.Error!?*model.LineTable {
    var line_table: ?*model.LineTable = null;
    for (info.lines) |lines| {
        if (lines.line_nums.len == 0) continue;
        const src_file = try src_files.lookup(arena, map, lines.file_name) orelse continue;
        const lt = line_table orelse blk: {
            const fresh = try line_tables.push(arena, 256);
            line_table = fresh;
            break :blk fresh;
        };
        _ = building.lineTablePushSequence(arena, line_tables, lt, src_file, lines.voffs, lines.line_nums, lines.col_nums) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // `lineArrayFromData` makes the slices to size
            error.SequenceSizesDiffer => unreachable,
        };
    }
    return line_table;
}

/// Fills `dst` with the header of `unit`, its main line table and its
/// address ranges.
pub fn fillUnit(dst: *model.Unit, unit: *const params.CompUnit, line_table: ?*model.LineTable) void {
    dst.unit_name = unitName(unit.obj_name);
    dst.compiler_name = unit.sym.info.compiler_name;
    dst.object_file = objectFile(unit.obj_name);
    dst.archive_file = unit.group_name;
    dst.language = canonical.languageFromCvLanguage(unit.sym.info.language);
    dst.line_table = line_table;
    dst.voff_ranges = unit.ranges;
}

test "rdi frompdb: unit and object names" {
    try std.testing.expectEqualStrings("prog.obj", unitName("C:\\build\\prog.obj"));
    try std.testing.expectEqualStrings("dir/", unitName("dir/"));
    try std.testing.expectEqualStrings("", objectFile("* Linker *"));
    try std.testing.expectEqualStrings("", objectFile("Import:KERNEL32.dll"));
    try std.testing.expectEqualStrings("C:\\b\\a.obj", objectFile("C:\\b\\a.obj"));
}
