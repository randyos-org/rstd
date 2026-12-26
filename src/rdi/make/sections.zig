//! A bake's output: one serialized section per section kind, and the file
//! they make (header, section table, then each section's data, 8-byte
//! aligned). Ported from the RAD Debugger's `lib_rdi_make/rdi_make.c`
//! ("Serializing") at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");

const Allocator = std.mem.Allocator;

/// `RDIM_SerializedSection`: its data (`encoded_size` bytes), how they
/// are encoded and their size unpacked.
pub const SerializedSection = struct {
    data: []const u8 = "",
    unpacked_size: u64 = 0,
    encoding: format.SectionEncoding = .unpacked,

    pub fn encodedSize(s: SerializedSection) u64 {
        return s.data.len;
    }
};

/// `RDIM_SerializedSectionBundle`.
pub const SerializedSectionBundle = struct {
    sections: [format.SectionKind.count]SerializedSection = @splat(.{}),
    /// rstd's own sections (`../call_sites.zig`, `../frames.zig`), after the
    /// format's; the last with no data the file has none of.
    call_sites: SerializedSection = .{},
    frames: SerializedSection = .{},
};

/// `RDIM_BakeResults`.
pub const BakeResults = struct {
    section_bundle: SerializedSectionBundle = .{},
};

/// `rdim_serialized_section_make_unpacked`, for an array of any element
/// type (`rdim_serialized_section_make_unpacked_array`).
pub fn makeUnpacked(items: anytype) SerializedSection {
    const bytes = std.mem.sliceAsBytes(items);
    return .{ .data = bytes, .unpacked_size = bytes.len };
}

/// `rdim_file_blobs_from_section_bundle`: the file's pieces in order. The
/// header and section table are allocated from `arena`; the sections'
/// data is referred to, not copied.
pub fn fileBlobs(arena: Allocator, bundle: *const SerializedSectionBundle) Allocator.Error![]const []const u8 {
    const both = [_]SerializedSection{ bundle.call_sites, bundle.frames };
    const own = both[0..if (bundle.frames.data.len != 0) 2 else if (bundle.call_sites.data.len != 0) 1 else 0];
    const all = try std.mem.concat(arena, SerializedSection, &.{ &bundle.sections, own });
    const count: u32 = @intCast(all.len);
    var blobs: std.ArrayList([]const u8) = .empty;
    const zeros: *const [8]u8 = &@splat(0);
    var size: u64 = 0;

    const header = try arena.create(format.Header);
    const table = try arena.alloc(format.Section, count);
    try blobs.append(arena, std.mem.asBytes(header));
    size += @sizeOf(format.Header);
    size = try alignTo8(arena, &blobs, zeros, size);
    const data_section_off = size;
    try blobs.append(arena, std.mem.sliceAsBytes(table));
    size += @sizeOf(format.Section) * count;

    // Field by field, so that the padding stays zero.
    @memset(std.mem.asBytes(header), 0);
    header.magic = format.magic;
    header.encoding_version = format.encoding_version;
    header.data_section_off = @truncate(data_section_off);
    header.data_section_count = count;
    for (all, table) |s, *dst| {
        var off: u64 = 0;
        if (s.data.len != 0) {
            size = try alignTo8(arena, &blobs, zeros, size);
            off = size;
            try blobs.append(arena, s.data);
            size += s.data.len;
        }
        dst.* = .{ .encoding = s.encoding, .off = off, .encoded_size = s.data.len, .unpacked_size = s.unpacked_size };
    }
    return blobs.items;
}

fn alignTo8(arena: Allocator, blobs: *std.ArrayList([]const u8), zeros: *const [8]u8, size: u64) Allocator.Error!u64 {
    const aligned = std.mem.alignForward(u64, size, 8);
    if (aligned != size) try blobs.append(arena, zeros[0..@intCast(aligned - size)]);
    return aligned;
}

/// The whole file in one allocation of `gpa`, which the caller frees.
pub fn fileBytes(gpa: Allocator, bundle: *const SerializedSectionBundle) Allocator.Error![]u8 {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const blobs = try fileBlobs(scratch.allocator(), bundle);
    var total: usize = 0;
    for (blobs) |b| total += b.len;
    const out = try gpa.alloc(u8, total);
    var off: usize = 0;
    for (blobs) |b| {
        @memcpy(out[off..][0..b.len], b);
        off += b.len;
    }
    return out;
}
