//! What the converter's tests share: a DWARF test program converted and
//! read back, over the other converter's helpers.

const std = @import("std");
const fromdwarf = @import("../__root__.zig");
const rdi = @import("../../__root__.zig");
const pe = @import("../../../pe/__root__.zig");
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

/// The 32-bit number at `voff` of an image as the linker wrote it.
pub fn imageInt(image: []const u8, voff: u64) !u32 {
    var info: pe.BinInfo = try .init(gpa, image);
    defer info.deinit(gpa);
    const s = info.sections[pe.coff.sectionFromVoff(info.sections, voff) orelse return error.NoSection];
    const at: usize = @intCast(voff - s.virtual_address + s.pointer_to_raw_data);
    return std.mem.readInt(u32, image[at..][0..4], .little);
}

/// The 32-bit number that thread storage has at `off` as a thread starts.
pub fn imageTlsInt(image: []const u8, off: u64) !u32 {
    var info: pe.BinInfo = try .init(gpa, image);
    defer info.deinit(gpa);
    return imageInt(image, info.tls_header.raw_data_start - info.image_base + off);
}
