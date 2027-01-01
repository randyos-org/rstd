//! Thread-local storage: the TLS directory's callbacks, and where a loaded
//! image's TLS index lives. Ported from the RAD Debugger's `pe/pe.c`
//! (`pe_tls_from_data`, `pe_base_reloc_block_list_from_data`,
//! `pe_tls_rng_from_bin_base_vaddr`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const coff = @import("coff.zig");
const BinInfo = @import("BinInfo.zig");

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

pub const Tls = struct {
    header: format.TlsHeader64 = .{},
    /// The callbacks' addresses, up to the list's zero.
    callback_addrs: []u64 = &.{},

    pub fn deinit(t: *Tls, gpa: Allocator) void {
        gpa.free(t.callback_addrs);
        t.* = undefined;
    }
};

/// The TLS directory at `tls_frange` and its callbacks; empty for a machine
/// other than x86 and x64 (the reference's `NotImplemented`). `pe_tls_from_data`.
pub fn tlsFromData(gpa: Allocator, machine: BinInfo.Machine, image_base: u64, sections: []const coff.SectionHeader, raw_data: []const u8, tls_frange: Range) Allocator.Error!Tls {
    const raw_tls = tls_frange.of(raw_data);
    var header: format.TlsHeader64 = .{};
    const wide = switch (machine) {
        .I386 => false,
        .AMD64 => true,
        else => return .{},
    };
    if (wide) {
        header = bytes.readAt(format.TlsHeader64, raw_tls, 0) orelse .{};
    } else if (bytes.readAt(format.TlsHeader32, raw_tls, 0)) |h| header = .{
        .raw_data_start = h.raw_data_start,
        .raw_data_end = h.raw_data_end,
        .index_address = h.index_address,
        .callbacks_address = h.callbacks_address,
        .zero_fill_size = h.zero_fill_size,
        .characteristics = h.characteristics,
    };
    const size: u64 = if (wide) 8 else 4;
    const foff = coff.foffFromVoff(sections, header.callbacks_address -% image_base);
    // each one is read from `raw_data`, so they are fewer than its bytes
    var count: usize = 0;
    while (readAddr(raw_data, foff + count * size, wide)) |a| : (count += 1) {
        if (a == 0) break;
    }
    const addrs = try gpa.alloc(u64, count);
    for (addrs, 0..) |*a, i| a.* = readAddr(raw_data, foff + i * size, wide).?;
    return .{ .header = header, .callback_addrs = addrs };
}

fn readAddr(data: []const u8, off: u64, wide: bool) ?u64 {
    return if (wide) bytes.readAt(u64, data, off) else if (bytes.readAt(u32, data, off)) |v| v else null;
}

/// A block of base relocations: a page and its 16-bit entries, each a kind
/// in the top four bits and an offset in the page below.
pub const BaseRelocBlock = struct {
    page_virt_off: u32,
    /// Unaligned entries in the image.
    raw_entries: []const u8,

    pub fn count(b: BaseRelocBlock) usize {
        return b.raw_entries.len / 2;
    }

    pub fn entry(b: BaseRelocBlock, i: usize) u16 {
        return bytes.readAt(u16, b.raw_entries, i * 2).?;
    }
};

/// Iterates the blocks of the base relocation directory, up to a block of
/// size 0. `pe_base_reloc_block_list_from_data`.
pub const BaseRelocIterator = struct {
    raw: []const u8,
    off: u64 = 0,

    pub fn next(it: *BaseRelocIterator) ?BaseRelocBlock {
        const page = bytes.readAt(u32, it.raw, it.off) orelse return null;
        const size = bytes.readAt(u32, it.raw, it.off + 4) orelse return null;
        if (size < 8) return null;
        const entries = bytes.clampedSlice(it.raw, it.off + 8, it.off + size);
        it.off += size;
        return .{ .page_virt_off = page, .raw_entries = entries };
    }
};

/// Where the TLS index lives (an address, 4 bytes) in the image loaded at
/// `base_vaddr`, following the base relocation of the TLS directory's
/// pointer to it. `pe_tls_rng_from_bin_base_vaddr`, which answers a virtual
/// offset instead where no relocation applies.
pub fn tlsIndexRange(info: *const BinInfo, data: []const u8, base_vaddr: u64) Range {
    var result = info.tls_header.index_address -% info.image_base +% base_vaddr;
    const addr_size = info.addressSize();
    if (addr_size != 0) find: {
        const raw = info.data_dir_franges[@backingInt(format.DataDirectoryIndex.base_reloc)].of(data);
        var it: BaseRelocIterator = .{ .raw = raw };
        while (it.next()) |block| {
            var i: usize = 0;
            while (i < block.count()) {
                const reloc = block.entry(i);
                const kind: u4 = @intCast(reloc >> 12);
                // the reference masks 13 bits (`PE_BaseRelocOffsetFromEntry`), one of the kind's
                const apply_voff = @as(u64, block.page_virt_off) + (reloc & 0x0fff);
                const apply_foff = info.foffFromVoff(apply_voff);
                const apply_to: u64 = if (addr_size == 8) bytes.readAt(u64, data, apply_foff) orelse 0 else bytes.readAt(u32, data, apply_foff) orelse 0;
                if (apply_to == info.tls_header.index_address) {
                    const diff = base_vaddr -% info.image_base;
                    switch (kind) {
                        format.BaseRelocKind.high => result = (((apply_to & 0xffff) << 16) + ((diff & 0xffff_ffff) >> 16)) & 0xffff,
                        format.BaseRelocKind.low => result = ((apply_to & 0xffff) + (diff & 0xffff_ffff)) & 0xffff,
                        format.BaseRelocKind.highlow => result = (apply_to & 0xffff_ffff) + (diff & 0xffff_ffff),
                        format.BaseRelocKind.highadj => if (i + 1 < block.count()) {
                            const adj: u64 = block.entry(i + 1) & 0x0fff;
                            const sum = ((apply_to & 0xffff) << 16) + adj + (diff & 0xffff_ffff) + 0x8000;
                            result = (sum >> 16) & 0xffff;
                        },
                        format.BaseRelocKind.dir64 => result = apply_to +% diff,
                        else => {},
                    }
                    break :find;
                }
                i += if (kind == format.BaseRelocKind.highadj) 2 else 1;
            }
        }
    }
    return .{ .min = result, .max = result + 4 };
}
