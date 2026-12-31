//! Unpacking an RDI file's packed sections into a file with none: LZB or
//! Zstandard, then undoing the byte shuffle and address deltas of address
//! sections. Ported from the RAD Debugger's `lib_rdi/rdi_parse.c`
//! (`rdi_decompressed_size_from_parsed`, `rdi_decompress_parsed`,
//! `rdi_address_stride_from_section_kind`, `rdi_address_delta`,
//! `rdi_byte_shuffle_8`) at d33d0a49 (MIT; Epic Games Tools); Zstandard
//! through `std.compress.zstd`.

const std = @import("std");
const format = @import("format.zig");
const parse_ = @import("parse.zig");
const lzb = @import("lzb.zig");

const Allocator = std.mem.Allocator;
const Parsed = parse_.Parsed;
const Section = format.Section;
const SectionKind = format.SectionKind;

pub const DecompressError = parse_.ParseError || Allocator.Error || error{
    /// `UnsupportedSectionEncoding`.
    UnknownEncoding,
    /// `DecompressionFailed`.
    DecompressionFailed,
};

fn alignUp8(x: u64) u64 {
    return (x +| 7) & ~@as(u64, 7);
}

/// `rdi_decompressed_size_from_parsed`: the size of the file once every
/// section is unpacked, each at an 8-byte boundary; 0 where `p` does not
/// parse.
pub fn decompressedSize(p: *const Parsed) u64 {
    const checked = parse_.parse(p.raw_data) catch return 0;
    var size = alignUp8(checked.sections_off + checked.sections_count * @sizeOf(Section));
    for (0..@intCast(checked.sections_count)) |i| {
        size = alignUp8(size +| checked.section(i).unpacked_size);
    }
    return size;
}

/// `rdi_address_stride_from_section_kind`: the size of the address
/// records a packed section was delta-coded in, 0 for other sections.
pub fn addressStride(kind: SectionKind) u32 {
    return switch (kind) {
        .line_info_voffs, .source_line_map_voffs, .scope_voff_data => 8,
        .unit_vmap, .scope_vmap, .global_vmap => 16,
        else => 0,
    };
}

/// `rdi_address_delta`: within each block of 8192 bytes, the 8-byte
/// address at every `stride` bytes becomes its delta from the one before
/// (`inverse` undoes it).
pub fn addressDelta(data: []u8, stride: u32, inverse: bool) void {
    var off: usize = 0;
    while (off < data.len) {
        const block_size = @min(data.len - off, format.byte_shuffle_block_size);
        var previous: u64 = 0;
        var pos: usize = 0;
        while (pos < block_size) : (pos += stride) {
            // the reference reads 8 bytes even where fewer are left
            if (off + pos + 8 > data.len) break;
            const at = data[off + pos ..][0..8];
            var value = std.mem.readInt(u64, at, .little);
            const original = value;
            if (inverse) {
                value +%= previous;
                previous = value;
            } else {
                value -%= previous;
                previous = original;
            }
            std.mem.writeInt(u64, at, value, .little);
        }
        off += block_size;
    }
}

/// `rdi_byte_shuffle_8`: within each block of 8192 bytes, the n-th bytes
/// of all its 8-byte words are put together (`inverse` undoes it); a
/// block's last `size % 8` bytes stay where they are.
pub fn byteShuffle8(data: []u8, inverse: bool) void {
    var block: [format.byte_shuffle_block_size]u8 = undefined;
    var off: usize = 0;
    while (off < data.len) {
        const block_size = @min(data.len - off, block.len);
        const count = block_size / 8;
        @memcpy(block[0..block_size], data[off..][0..block_size]);
        for (0..8) |byte| {
            for (0..count) |idx| {
                if (inverse) {
                    data[off + 8 * idx + byte] = block[byte * count + idx];
                } else {
                    data[off + byte * count + idx] = block[8 * idx + byte];
                }
            }
        }
        off += block_size;
    }
}

/// `rdi_decompress_parsed`: writes into `dst` the file `p` with every
/// section unpacked; `dst` must hold `decompressedSize(p)` bytes. `gpa`
/// holds Zstandard's output while it is checked.
pub fn decompressInto(p: *const Parsed, gpa: Allocator, dst: []u8) DecompressError!void {
    const checked = try parse_.parse(p.raw_data);
    const required = decompressedSize(&checked);
    if (required == 0 or required > dst.len) return error.SectionPastEnd;

    const data_section_off = checked.sections_off;
    const table_end = data_section_off + checked.sections_count * @sizeOf(Section);
    @memcpy(dst[0..@intCast(table_end)], checked.raw_data[0..@intCast(table_end)]);
    var off = alignUp8(table_end);
    @memset(dst[@intCast(table_end)..@intCast(off)], 0);

    for (0..@intCast(checked.sections_count)) |idx| {
        const src = checked.section(idx);
        const resident = if (src.encoding == .unpacked) src.unpacked_size else src.encoded_size;
        if (src.off > checked.raw_data.len or resident > checked.raw_data.len - src.off or
            off > dst.len or src.unpacked_size > dst.len - off or
            dst.len - off - src.unpacked_size < (8 - src.unpacked_size % 8) % 8)
        {
            return error.SectionPastEnd;
        }
        const stride = addressStride(@fromBackingInt(@as(u32, @intCast(idx))));
        if (src.encoding != .unpacked and stride != 0 and src.unpacked_size % stride != 0) return error.SectionPastEnd;

        var dst_entry = src;
        dst_entry.encoding = .unpacked;
        dst_entry.off = off;
        writeSection(dst[@intCast(data_section_off + idx * @sizeOf(Section))..][0..@sizeOf(Section)], dst_entry);

        const src_data = checked.raw_data[@intCast(src.off)..][0..@intCast(resident)];
        const dst_data = dst[@intCast(off)..][0..@intCast(src.unpacked_size)];
        switch (src.encoding) {
            .unpacked => @memcpy(dst_data, src_data),
            .lzb => {
                const used = lzb.decode(src_data, dst_data) catch return error.DecompressionFailed;
                if (used != src_data.len) return error.DecompressionFailed;
            },
            .zstd => try zstdDecode(gpa, src_data, dst_data),
            _ => return error.UnknownEncoding,
        }
        if (src.encoding != .unpacked and stride != 0) {
            byteShuffle8(dst_data, true);
            addressDelta(dst_data, stride, true);
        }
        const end = off + src.unpacked_size;
        off = alignUp8(end);
        @memset(dst[@intCast(end)..@intCast(off)], 0);
    }
}

/// `decompressInto` a new buffer of `gpa`'s, which the caller frees.
pub fn decompressAlloc(p: *const Parsed, gpa: Allocator) DecompressError![]u8 {
    const size = decompressedSize(p);
    if (size == 0) return error.SectionPastEnd;
    const dst = try gpa.alloc(u8, std.math.cast(usize, size) orelse return error.OutOfMemory);
    errdefer gpa.free(dst);
    try decompressInto(p, gpa, dst);
    return dst;
}

fn writeSection(out: []u8, s: Section) void {
    std.mem.writeInt(u32, out[0..4], @backingInt(s.encoding), .little);
    std.mem.writeInt(u32, out[4..8], s.pad, .little);
    std.mem.writeInt(u64, out[8..16], s.off, .little);
    std.mem.writeInt(u64, out[16..24], s.encoded_size, .little);
    std.mem.writeInt(u64, out[24..32], s.unpacked_size, .little);
}

/// One Zstandard section into `dst`, which it must fill exactly: in one
/// buffer, as the reference's `ZSTD_decompressDCtx`, so that no window is
/// kept apart, and with zstd's default limit on a frame's window
/// (`ZSTD_WINDOWLOG_LIMIT_DEFAULT` of `zstd.h`, 27).
fn zstdDecode(gpa: Allocator, src: []const u8, dst: []u8) DecompressError!void {
    // a block's room past the end, so that output too long is seen
    const buf = try gpa.alloc(u8, std.math.add(usize, dst.len, std.compress.zstd.block_size_max) catch return error.OutOfMemory);
    defer gpa.free(buf);
    var in: std.Io.Reader = .fixed(src);
    var zd: std.compress.zstd.Decompress = .init(&in, &.{}, .{ .window_len = 1 << 27 });
    var out: std.Io.Writer = .fixed(buf);
    const n = zd.reader.streamRemaining(&out) catch return error.DecompressionFailed;
    if (n != dst.len) return error.DecompressionFailed;
    @memcpy(dst, buf[0..n]);
}
