//! Test-only: an RDI file written section by section, byte by byte.

const std = @import("std");
const format = @import("../format.zig");

const Allocator = std.mem.Allocator;
const SectionKind = format.SectionKind;

pub const File = struct {
    sections: [SectionKind.count]Sec = @splat(.{}),
    version: u32 = format.encoding_version,

    const Sec = struct {
        data: std.ArrayList(u8) = .empty,
        encoding: format.SectionEncoding = .unpacked,
        unpacked_size: u64 = 0,
    };

    pub fn deinit(f: *File, gpa: Allocator) void {
        for (&f.sections) |*s| s.data.deinit(gpa);
    }

    /// Elements of `kind`, little-endian as the hosts the tests run on.
    pub fn put(f: *File, gpa: Allocator, comptime kind: SectionKind, items: []const format.ElementType(kind)) Allocator.Error!void {
        const s = &f.sections[@backingInt(kind)];
        try s.data.appendSlice(gpa, std.mem.sliceAsBytes(items));
        s.unpacked_size = s.data.items.len;
    }

    /// A section stored packed: `data` in `encoding`, `unpacked_size` once
    /// unpacked.
    pub fn putPacked(f: *File, gpa: Allocator, kind: SectionKind, encoding: format.SectionEncoding, data: []const u8, unpacked_size: u64) Allocator.Error!void {
        const s = &f.sections[@backingInt(kind)];
        s.data.clearRetainingCapacity();
        try s.data.appendSlice(gpa, data);
        s.encoding = encoding;
        s.unpacked_size = unpacked_size;
    }

    /// The file: header, section table, then each section at an 8-byte
    /// boundary.
    pub fn bytes(f: *const File, gpa: Allocator) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        const header: format.Header = .{
            .magic = format.magic,
            .encoding_version = f.version,
            .data_section_off = @sizeOf(format.Header),
            .data_section_count = SectionKind.count,
        };
        try out.appendSlice(gpa, std.mem.asBytes(&header));
        const table_at = out.items.len;
        try out.appendNTimes(gpa, 0, SectionKind.count * @sizeOf(format.Section));
        for (f.sections, 0..) |s, i| {
            try out.appendNTimes(gpa, 0, (8 - out.items.len % 8) % 8);
            const sec: format.Section = .{
                .encoding = s.encoding,
                .off = if (s.data.items.len == 0) 0 else out.items.len,
                .encoded_size = s.data.items.len,
                .unpacked_size = s.unpacked_size,
            };
            @memcpy(out.items[table_at + i * @sizeOf(format.Section) ..][0..@sizeOf(format.Section)], std.mem.asBytes(&sec));
            try out.appendSlice(gpa, s.data.items);
        }
        return out.toOwnedSlice(gpa);
    }
};
