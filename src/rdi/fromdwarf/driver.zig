//! From a PE image with DWARF to the bake parameters: its headers and
//! debug sections read, then the stages in order (`d2r_convert`).

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const pe = @import("../../pe/__root__.zig");
const format = @import("../format.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const canonical = @import("../frompdb/cv2r/canonical.zig");
const helpers = @import("../frompdb/cv2r/helpers.zig");
const context = @import("context.zig");
const functions = @import("functions.zig");
const procedures = @import("procedures.zig");
const type_table = @import("types/table.zig");
const udts = @import("types/udts.zig");
const units = @import("units.zig");
const variables = @import("variables.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// `D2R_ConvertParams`, with an image in place of its parts.
pub const Params = struct {
    /// The image's name; only the part past its last slash is kept.
    exe_name: []const u8 = "",
    /// The image's bytes, which hold its DWARF.
    exe_data: []const u8,
    subset_flags: model.SubsetFlags = model.subset_flag_all,
    /// Leave out the producer's name.
    deterministic: bool = false,
    /// Keep a link name only where the name is empty.
    single_symbol_name: bool = false,
    /// What the file says made it.
    producer_name: []const u8 = "",
    /// Threads to bake on; the result is the same for any.
    thread_count: usize = 1,
};

pub const Error = pe.BinInfo.Error || dwarf.File.Error || error{
    /// An image for another machine than x64.
    UnsupportedMachine,
};

/// Whether `data` is a PE image with DWARF in it.
pub fn hasDwarf(gpa: Allocator, data: []const u8) Allocator.Error!bool {
    if (!pe.BinInfo.checkMagic(data)) return false;
    var info = pe.BinInfo.init(gpa, data) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer info.deinit(gpa);
    return dwarf.Sections.fromPe(&info, data).hasInfo();
}

pub fn convert(arena: Allocator, p: Params) Error!model.BakeParams {
    const info: pe.BinInfo = try .init(arena, p.exe_data);
    if (info.machine != .AMD64) return error.UnsupportedMachine;
    const file = try arena.create(dwarf.File);
    file.* = try .open(arena, .fromPe(&info, p.exe_data));

    var c: Context = .{ .arena = arena, .p = &p, .info = &info, .f = file };
    try units.build(&c);
    try type_table.build(&c);
    try udts.build(&c);
    c.functions = try functions.read(&c);
    try procedures.build(&c);
    try functions.build(&c);
    try variables.buildGlobals(&c);
    return bundle(&c);
}

/// "fill bake params".
fn bundle(c: *Context) Allocator.Error!model.BakeParams {
    const p = c.p;
    var voff_max: u64 = 0;
    var binary_sections: model.BinarySectionList = .{};
    for (c.info.sections, 0..) |*s, i| {
        const voff_opl = @as(u64, s.virtual_address) + s.virtual_size;
        voff_max = @max(voff_max, voff_opl);
        if (!c.has(.binary_sections)) continue;
        const sec = try building.binarySectionListPush(c.arena, &binary_sections);
        sec.* = .{
            .name = c.info.sectionName(p.exe_data, i),
            .flags = canonical.binarySectionFlagsFromCoff(s.flags),
            .voff_first = s.virtual_address,
            .voff_opl = voff_opl,
            .foff_first = s.pointer_to_raw_data,
            .foff_opl = @as(u64, s.pointer_to_raw_data) + s.size_of_raw_data,
        };
    }

    // each line sequence to its file
    var ltn = c.line_tables.first;
    while (ltn) |n| : (ltn = n.next) {
        for (n.items()) |*lt| {
            var seq = lt.first_seq;
            while (seq) |s| : (seq = s.next) {
                if (s.v.src_file) |f| try building.srcFilePushLineSequence(c.arena, &c.src_files.list, f, &s.v);
            }
        }
    }

    return .{
        .subset_flags = p.subset_flags,
        .top_level_info = .{
            .arch = .x64,
            .exe_name = helpers.skipLastSlash(p.exe_name),
            .exe_hash = format.hash(p.exe_data),
            .voff_max = voff_max,
            .producer_name = if (p.deterministic) "" else p.producer_name,
        },
        .binary_sections = binary_sections,
        .units = c.units,
        .namespaces = c.namespaces.list,
        .types = c.types.list,
        .udts = c.udts,
        .src_files = c.src_files.list,
        .line_tables = c.line_tables,
    };
}
