//! The debug directory, and in its CodeView record the PDB's path, GUID and
//! age. Ported from the RAD Debugger's `pe/pe.c`
//! (`pe_debug_info_list_from_raw_debug_dir`, `PE_DebugInfo`) at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;
const format = rstd.pe.format;

const Allocator = std.mem.Allocator;

pub const DebugDirectory = std.coff.DebugDirectoryEntry;

/// What a CodeView record says of an image's debug information.
pub const CodeView = struct {
    /// The record's magic number, 0 where there is none.
    magic: u32 = 0,
    /// The PDB's (or RDI's) path, as the linker wrote it; points into the
    /// bytes it was read from.
    path: []const u8 = "",
    guid: format.Guid = std.mem.zeroes(format.Guid),
    age: u32 = 0,
};

/// One entry of the debug directory, with its CodeView record read.
pub const DebugInfo = struct {
    header: DebugDirectory,
    /// The CodeView record's magic number, 0 for other entries.
    cv_magic: u32 = 0,
    /// The PDB's (or RDI's) path, as the linker wrote it; points into the image.
    path: []const u8 = "",
    guid: format.Guid = std.mem.zeroes(format.Guid),
    age: u32 = 0,
};

/// The CodeView record at `foff` in `data`; empty where it is of no kind
/// that names debug information.
pub fn codeViewAt(data: []const u8, foff: u64) CodeView {
    var out: CodeView = .{ .magic = bytes.readAt(u32, data, foff) orelse 0 };
    switch (out.magic) {
        format.codeview_pdb20_magic => if (bytes.readAt(format.CvHeaderPdb20, data, foff)) |cv| {
            out.path = bytes.cstrAt(data, foff + @sizeOf(format.CvHeaderPdb20));
            out.age = cv.age;
        },
        format.codeview_pdb70_magic => if (bytes.readAt(format.CvHeaderPdb70, data, foff)) |cv| {
            out.path = bytes.cstrAt(data, foff + @sizeOf(format.CvHeaderPdb70));
            out.guid = cv.guid;
            out.age = cv.age;
        },
        format.codeview_rdi_magic => if (bytes.readAt(format.CvHeaderRdi, data, foff)) |cv| {
            out.path = bytes.cstrAt(data, foff + @sizeOf(format.CvHeaderRdi));
            out.guid = cv.guid;
        },
        else => {},
    }
    return out;
}

/// Each entry of the debug directory `raw_debug_dir`, whose records are read
/// from `raw_image`. `pe_debug_info_list_from_raw_debug_dir`.
pub fn debugInfos(gpa: Allocator, raw_image: []const u8, raw_debug_dir: []const u8) Allocator.Error![]DebugInfo {
    const count = raw_debug_dir.len / @sizeOf(DebugDirectory);
    const out = try gpa.alloc(DebugInfo, count);
    for (out, 0..) |*n, i| {
        const entry = bytes.readAt(DebugDirectory, raw_debug_dir, i * @sizeOf(DebugDirectory)).?;
        n.* = .{ .header = entry };
        if (entry.type != .CODEVIEW) continue;
        const cv = codeViewAt(raw_image, entry.pointer_to_raw_data);
        n.cv_magic = cv.magic;
        n.path = cv.path;
        n.guid = cv.guid;
        n.age = cv.age;
    }
    return out;
}
