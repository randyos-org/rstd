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
const frames = @import("frames.zig");
const functions = @import("functions.zig");
const procedures = @import("procedures.zig");
const src_files = @import("src_files.zig");
const type_table = @import("types/table.zig");
const udts = @import("types/udts.zig");
const units = @import("units.zig");
const variables = @import("variables.zig");
const x86_frames = @import("../../unwind/x86_frames.zig");

const Allocator = std.mem.Allocator;
const Context = context.Context;

/// `D2R_ConvertParams`, with an image in place of its parts.
pub const Params = struct {
    /// The image's name; only the part past its last slash is kept.
    exe_name: []const u8 = "",
    /// The image's bytes, which hold its DWARF.
    exe_data: []const u8,
    /// The bytes of the `.dwo` files it names (`splitFiles`), as many as
    /// there are; one that is not of this image is left out.
    dwo_files: []const []const u8 = &.{},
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
    /// An image for another machine than x64 and x86.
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

/// A file with a part of an image's DWARF.
pub const SplitFile = struct {
    path: []const u8,
    /// The unit of the image's it is for.
    id: u64,

    /// Whether `data` is that file as it was when the image was made.
    pub fn matches(s: *const SplitFile, gpa: Allocator, data: []const u8) Allocator.Error!bool {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        return dwarf.split.hasUnit(arena_state.allocator(), &.fromDwo(data), s.id);
    }
};

/// The files that `exe_data`'s DWARF names, for the caller to read; none
/// for an image without any or one that does not read. All is allocated
/// from `arena`.
pub fn splitFiles(arena: Allocator, exe_data: []const u8) Allocator.Error![]const SplitFile {
    if (!pe.BinInfo.checkMagic(exe_data)) return &.{};
    const info = pe.BinInfo.init(arena, exe_data) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return &.{},
    };
    const sections: dwarf.Sections = .fromPe(&info, exe_data);
    if (!sections.hasInfo()) return &.{};
    const all = try dwarf.split.skeletons(arena, &sections);
    const out = try arena.alloc(SplitFile, all.len);
    for (out, all) |*o, s| o.* = .{ .path = try src_files.join(arena, &.{ s.comp_dir, s.name }), .id = s.id };
    return out;
}

pub fn convert(arena: Allocator, p: Params) Error!model.BakeParams {
    const info: pe.BinInfo = try .init(arena, p.exe_data);
    if (info.machine != .AMD64 and info.machine != .I386) return error.UnsupportedMachine;
    const file = try arena.create(dwarf.File);
    const dwos = try arena.alloc(dwarf.Sections, p.dwo_files.len);
    for (dwos, p.dwo_files) |*s, data| s.* = .fromDwo(data);
    file.* = try .openSplit(arena, .fromPe(&info, p.exe_data), dwos);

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
            .arch = c.arch(),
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
        .call_sites = c.call_sites.items,
        .frames = try frameTable(c),
    };
}

/// The frames of a 32-bit image, by both of its sections; a name of more
/// than eight letters may be cut to them.
fn frameTable(c: *const Context) Allocator.Error!x86_frames.Table {
    if (c.info.machine != .I386) return .{};
    var spans: std.ArrayList(x86_frames.Span) = .empty;
    for (c.info.sections, 0..) |*s, i| {
        const name = c.info.sectionName(c.p.exe_data, i);
        const eql = std.mem.eql;
        const of: frames.Section = .{
            .data = dwarf.sections.contentOf(s, c.p.exe_data),
            .vaddr = c.info.image_base + s.virtual_address,
            .kind = if (eql(u8, name, ".debug_frame")) .debug_frame else if (eql(u8, name, ".eh_frame") or eql(u8, name, ".eh_fram")) .eh_frame else continue,
        };
        try frames.read(c.arena, &spans, of, c.info.image_base);
    }
    var b: x86_frames.Builder = .{};
    try b.fill(c.arena, spans.items);
    return b.table();
}
