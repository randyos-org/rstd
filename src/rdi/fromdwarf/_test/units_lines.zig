//! The units, source files and line tables of the DWARF test programs.

const std = @import("std");
const fromdwarf = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");
const bins = @import("rstd_test_bins");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const lookup = rdi.lookup;

test "rdi fromdwarf: every marked line maps to code and back" {
    for (common.programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
        for ([_][]const u8{ "add_sum", "add_return", "scale_body", "sum_step", "sum_return", "main_last", "main_add", "main_nested", "main_return" }) |name| {
            const line = common.markLine(name);
            const voff = lookup.firstVoffFromSourceFileLineNum(&conv.p, sf.file, line);
            if (voff == 0 and prog.optimized) continue;
            try testing.expect(voff != 0);
            const l = lookup.lineFromVoff(&conv.p, voff);
            // the lookup rounds up to the next line with code
            if (prog.optimized and l.line_num > line) continue;
            try testing.expectEqual(line, l.line_num);
            try testing.expectEqual(sf.idx, l.file_idx);
        }
        var buf: [32]u8 = undefined;
        try testing.expectEqual(@as(usize, if (prog.version >= 5) 16 else 0), conv.checksum(sf.file, &buf).len);
    }
}

test "rdi fromdwarf: inlined code is at the line that calls it" {
    var conv = try common.convert(common.programs[1], 1);
    defer conv.deinit();
    const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
    // the main table has no line of the inlined functions, only the call's
    for ([_][]const u8{ "twice_body", "nested_body" }) |name| {
        const unit = lookup.unitFromVoff(&conv.p, lookup.firstVoffFromSourceFileLineNum(&conv.p, sf.file, common.markLine("main_nested")));
        const lt = rdi.lines.parsedFromLineTable(&conv.p, conv.p.element(.line_tables, unit.line_table_idx));
        var i: u64 = 0;
        while (i < lt.count) : (i += 1) try testing.expect(lt.lines.get(i).line_num != common.markLine(name));
    }
}

test "rdi fromdwarf: a unit's names and language" {
    var conv = try common.convert(common.programs[0], 1);
    defer conv.deinit();
    const units = conv.p.table(.units);
    var found = false;
    var i: u64 = 1;
    while (i < units.len) : (i += 1) {
        const u = units.get(i);
        if (!std.mem.eql(u8, conv.p.stringFromIdx(u.unit_name_string_idx), "dwarf.c")) continue;
        found = true;
        try testing.expectEqual(rdi.format.Language.c, u.language);
        const path = try rdi.local.pathFromPathNodeIdx(gpa, &conv.p, u.source_file_path_node);
        defer gpa.free(path);
        try testing.expect(std.mem.endsWith(u8, path, "test/bins/dwarf.c"));
        try testing.expect(std.mem.startsWith(u8, conv.p.stringFromIdx(u.compiler_name_string_idx), "clang"));
    }
    try testing.expect(found);
}

test "rdi fromdwarf: the same file for any thread count" {
    var one = try common.convert(common.programs[1], 1);
    defer one.deinit();
    var four = try common.convert(common.programs[1], 4);
    defer four.deinit();
    try testing.expectEqualSlices(u8, one.file, four.file);
}

test "rdi fromdwarf: which images have DWARF" {
    try testing.expect(try fromdwarf.hasDwarf(gpa, common.programs[0].image));
    try testing.expect(!try fromdwarf.hasDwarf(gpa, bins.prog_c_image));
    try testing.expect(!try fromdwarf.hasDwarf(gpa, bins.prog_c_pdb));
    try testing.expectError(error.NoDebugInfo, fromdwarf.toFile(gpa, .{ .exe_data = bins.prog_c_image }));
}
