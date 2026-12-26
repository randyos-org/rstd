//! What the conversion needs of the image besides its DWARF, whichever
//! format it has: PE, or 64-bit ELF.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const elf = @import("../../elf/__root__.zig");
const pe = @import("../../pe/__root__.zig");
const canonical = @import("../frompdb/cv2r/canonical.zig");
const format = @import("../format.zig");

const Allocator = std.mem.Allocator;
const Image = @This();
const Flags = format.BinarySectionFlags;

arch: format.Arch,
/// The address its offsets count from.
base: u64,
/// Those in memory, in the order of the file.
sections: []const Section,
/// Its debug sections.
debug: dwarf.Sections,
/// The template of a thread's storage, by addresses.
tls_start: u64 = 0,
tls_size: u64 = 0,
/// The functions its symbol table names, as the linker has them.
symbols: []const Symbol,
/// A PE's function table.
pdata: []const u8 = "",
/// The sections of call frame information.
frames: []const Frames,

pub const Section = struct {
    name: []const u8,
    /// `format.BinarySectionFlags`.
    flags: u32,
    voff: u64,
    size: u64,
    file_offset: u64,
    file_size: u64,
};

/// `size` is 0 where the image does not say.
pub const Symbol = struct { name: []const u8, voff: u64, size: u64 = 0 };

pub const Frames = struct {
    data: []const u8,
    /// Where it is loaded.
    vaddr: u64 = 0,
    kind: enum { debug_frame, eh_frame },
};

pub const Error = pe.BinInfo.Error || elf.Error || error{
    /// An image for another machine than x64 and x86.
    UnsupportedMachine,
};

/// Whether `data` begins as an image of one of the formats does.
pub fn checkMagic(data: []const u8) bool {
    return pe.BinInfo.checkMagic(data) or elf.checkMagic(data);
}

/// The debug sections of the image `data`; none where it does not read.
pub fn debugSections(gpa: Allocator, data: []const u8) Allocator.Error!dwarf.Sections {
    if (elf.checkMagic(data)) {
        const f = elf.File.init(data) catch return .{};
        return .fromElf(&f);
    }
    if (!pe.BinInfo.checkMagic(data)) return .{};
    var info = pe.BinInfo.init(gpa, data) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{},
    };
    defer info.deinit(gpa);
    return .fromPe(&info, data);
}

pub fn read(arena: Allocator, data: []const u8) Error!Image {
    return if (elf.checkMagic(data)) fromElf(arena, data) else fromPe(arena, data);
}

/// Takes the debug sections, and the symbols where the image has none, from
/// the file `data`, which has them alone: its other sections are empty.
pub fn addDebugFile(image: *Image, arena: Allocator, data: []const u8) Error!void {
    const from: Image = try .read(arena, data);
    image.debug = from.debug;
    if (image.symbols.len == 0) image.symbols = from.symbols;
    var frames: std.ArrayList(Frames) = .empty;
    try frames.appendSlice(arena, image.frames);
    for (from.frames) |f| if (f.kind == .debug_frame and f.data.len != 0) try frames.append(arena, f);
    image.frames = frames.items;
}

fn fromPe(arena: Allocator, data: []const u8) Error!Image {
    const info: pe.BinInfo = try .init(arena, data);
    if (info.machine != .AMD64 and info.machine != .I386) return error.UnsupportedMachine;
    const sections = try arena.alloc(Section, info.sections.len);
    var frames: std.ArrayList(Frames) = .empty;
    for (sections, info.sections, 0..) |*o, *s, i| {
        const name = info.sectionName(data, i);
        o.* = .{
            .name = name,
            .flags = canonical.binarySectionFlagsFromCoff(s.flags),
            .voff = s.virtual_address,
            .size = s.virtual_size,
            .file_offset = s.pointer_to_raw_data,
            .file_size = s.size_of_raw_data,
        };
        // a 64-bit one has `.pdata`
        if (info.machine != .I386) continue;
        const eql = std.mem.eql;
        try frames.append(arena, .{
            .data = dwarf.sections.contentOf(s, data),
            .vaddr = info.image_base + s.virtual_address,
            // a name of more than eight letters may be cut to them
            .kind = if (eql(u8, name, ".debug_frame")) .debug_frame else if (eql(u8, name, ".eh_frame") or eql(u8, name, ".eh_fram")) .eh_frame else continue,
        });
    }
    var symbols: std.ArrayList(Symbol) = .empty;
    var it: pe.symbols.Iterator = .init(&info, data);
    while (it.next()) |s| {
        if (!s.isFunction() or s.name.len == 0) continue;
        try symbols.append(arena, .{ .name = s.name, .voff = s.voff(&info) orelse continue });
    }
    const tls = info.tls_header;
    return .{
        .arch = if (info.machine == .I386) .x86 else .x64,
        .base = info.image_base,
        .sections = sections,
        .debug = .fromPe(&info, data),
        .tls_start = tls.raw_data_start,
        .tls_size = (tls.raw_data_end -| tls.raw_data_start) + tls.zero_fill_size,
        .symbols = symbols.items,
        .pdata = pe.BinInfo.directory(&info, data, .exceptions) catch "",
        .frames = frames.items,
    };
}

fn fromElf(arena: Allocator, data: []const u8) Error!Image {
    const f: elf.File = try .init(data);
    if (f.header.machine != .X86_64) return error.UnsupportedMachine;
    const range = f.range() orelse return error.NotElf;
    var sections: std.ArrayList(Section) = .empty;
    var frames: std.ArrayList(Frames) = .empty;
    for (0..f.sectionCount()) |i| {
        const s = f.section(i) orelse continue;
        const eql = std.mem.eql;
        const kind: ?@FieldType(Frames, "kind") = if (eql(u8, s.name, ".debug_frame")) .debug_frame else if (eql(u8, s.name, ".eh_frame")) .eh_frame else null;
        if (kind) |k| try frames.append(arena, .{ .data = s.content(data), .vaddr = s.address, .kind = k });
        if (!s.flags.ALLOC or s.address < range.min or s.address >= range.max) continue;
        try sections.append(arena, .{
            .name = s.name,
            .flags = Flags.read | (if (s.flags.WRITE) Flags.write else 0) | (if (s.flags.EXECINSTR) Flags.execute else 0),
            .voff = s.address - range.min,
            .size = s.size,
            .file_offset = s.offset,
            .file_size = if (s.kind == .NOBITS) 0 else s.size,
        });
    }
    var out: Image = .{
        .arch = .x64,
        .base = range.min,
        .sections = sections.items,
        .debug = .fromElf(&f),
        .symbols = &.{},
        .frames = frames.items,
    };
    for (0..f.segmentCount()) |i| {
        const p = f.segment(i) orelse continue;
        if (p.kind != .TLS) continue;
        out.tls_start = p.address;
        out.tls_size = p.size;
    }
    var symbols: std.ArrayList(Symbol) = .empty;
    var it = f.symbols();
    while (it.next()) |s| {
        if (!s.isFunction() or s.name.len == 0) continue;
        try symbols.append(arena, .{ .name = s.name, .voff = out.voffFromAddress(s.address) orelse continue, .size = s.size });
    }
    out.symbols = symbols.items;
    return out;
}

/// The section that holds an offset.
pub fn sectionAt(image: *const Image, voff: u64) ?*const Section {
    for (image.sections) |*s| if (voff >= s.voff and voff - s.voff < s.size) return s;
    return null;
}

/// The virtual offset of an address; null for one outside the image's
/// sections, which is what a linker leaves of code it dropped.
pub fn voffFromAddress(image: *const Image, address: u64) ?u64 {
    if (address < image.base) return null;
    const voff = address - image.base;
    return if (image.sectionAt(voff) != null) voff else null;
}
