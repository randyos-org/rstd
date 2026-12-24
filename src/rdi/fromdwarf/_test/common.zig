//! What the converter's tests share: a DWARF test program converted and
//! read back, over the other converter's helpers.

const std = @import("std");
const fromdwarf = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");
const pdb_common = @import("../../frompdb/_test/common.zig");
pub const dwarf_common = @import("../../../dwarf/_test/common.zig");

const gpa = std.testing.allocator;

pub const markLine = dwarf_common.markLine;
pub const programs = dwarf_common.programs;
pub const cpp = dwarf_common.cpp;

/// Converted to an RDI file and parsed.
pub fn convert(prog: dwarf_common.Program, thread_count: usize) !pdb_common.Converted {
    const file = try fromdwarf.toFile(gpa, .{
        .exe_name = "C:\\out\\dwarf.exe",
        .exe_data = prog.image,
        .deterministic = true,
        .thread_count = thread_count,
    });
    errdefer gpa.free(file);
    return .{ .file = file, .p = try rdi.parse(file) };
}
