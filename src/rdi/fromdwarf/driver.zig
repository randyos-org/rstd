//! From a PE or ELF image with DWARF to the bake parameters: its headers and
//! debug sections read, then the stages in order (`d2r_convert`).

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const format = @import("../format.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const helpers = @import("../frompdb/cv2r/helpers.zig");
const context = @import("context.zig");
const frames = @import("frames.zig");
const functions = @import("functions.zig");
const Image = @import("Image.zig");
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
    /// Or the bytes of the file that has the DWARF and the symbols stripped
    /// from the image, made of it by `objcopy --only-keep-debug`
    /// (`dwarf.debug_link` finds its name).
    debug_data: []const u8 = "",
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

pub const Error = Image.Error || dwarf.File.Error;

/// Whether `data` is a PE or ELF image with DWARF in it.
pub fn hasDwarf(gpa: Allocator, data: []const u8) Allocator.Error!bool {
    const sections = try Image.debugSections(gpa, data);
    return sections.hasInfo();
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
    const sections = try Image.debugSections(arena, exe_data);
    if (!sections.hasInfo()) return &.{};
    const all = try dwarf.split.skeletons(arena, &sections);
    const out = try arena.alloc(SplitFile, all.len);
    for (out, all) |*o, s| o.* = .{ .path = try src_files.join(arena, &.{ s.comp_dir, s.name }), .id = s.id };
    return out;
}

pub fn convert(arena: Allocator, p: Params) Error!model.BakeParams {
    var image: Image = try .read(arena, p.exe_data);
    if (p.debug_data.len != 0) try image.addDebugFile(arena, p.debug_data);
    const file = try arena.create(dwarf.File);
    const dwos = try arena.alloc(dwarf.Sections, p.dwo_files.len);
    for (dwos, p.dwo_files) |*s, data| s.* = .fromDwo(data);
    file.* = try .openSplit(arena, image.debug, dwos);

    var c: Context = .{ .arena = arena, .p = &p, .image = &image, .f = file };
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
    for (c.image.sections) |*s| {
        voff_max = @max(voff_max, s.voff +| s.size);
        if (!c.has(.binary_sections)) continue;
        const sec = try building.binarySectionListPush(c.arena, &binary_sections);
        sec.* = .{
            .name = s.name,
            .flags = s.flags,
            .voff_first = s.voff,
            .voff_opl = s.voff +| s.size,
            .foff_first = s.file_offset,
            .foff_opl = s.file_offset +| s.file_size,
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

/// The frames of an image without `.pdata`, by all of its sections of them.
fn frameTable(c: *const Context) Allocator.Error!x86_frames.Table {
    var spans: std.ArrayList(x86_frames.Span) = .empty;
    for (c.image.frames) |section| try frames.read(c.arena, &spans, section, c.image.arch, c.image.base);
    var b: x86_frames.Builder = .{};
    try b.fill(c.arena, spans.items);
    return b.table();
}
