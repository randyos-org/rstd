//! The bytes a loaded image has in memory, from its file: what a debugger
//! reads of a process whose memory was not kept, as in a small minidump.

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("format.zig");
const BinInfo = @import("BinInfo.zig");
const tls = @import("tls.zig");

const Range = bytes.Range;

/// Reads `dst.len` bytes at virtual offset `voff` of the image loaded at
/// `base`, with its base relocations applied, stopping at the first byte the
/// file does not decide; the count read. What a program or the loader
/// writes is not the file's to say: a writable section and the import
/// address table read as nothing.
pub fn read(info: *const BinInfo, data: []const u8, base: u64, voff: u64, dst: []u8) u64 {
    var done: usize = 0;
    while (done < dst.len) {
        const part = partAt(info, data, voff +| done) orelse break;
        const n: usize = @intCast(@min(dst.len - done, part.len));
        const raw = part.raw[0..@min(n, part.raw.len)];
        @memcpy(dst[done..][0..raw.len], raw);
        // the loader fills a section past its data with zeros
        @memset(dst[done + raw.len ..][0 .. n - raw.len], 0);
        done += n;
    }
    if (base != info.image_base) relocate(info, data, base -% info.image_base, voff, dst[0..done]);
    return done;
}

/// The bytes from a virtual offset on that one part of the file decides.
const Part = struct {
    raw: []const u8,
    /// Counting the zeros after `raw`.
    len: u64,
};

fn partAt(info: *const BinInfo, data: []const u8, voff: u64) ?Part {
    const iat = info.data_dir_vranges[@backingInt(format.DataDirectoryIndex.import_addr)];
    if (iat.contains(voff)) return null;
    var end: u64 = std.math.maxInt(u64);
    if (iat.min > voff) end = iat.min;
    if (voff < info.section_table_range.max) {
        const raw = bytes.clampedSlice(data, voff, @min(end, info.section_table_range.max));
        return if (raw.len == 0) null else .{ .raw = raw, .len = raw.len };
    }
    for (info.sections) |s| {
        const v: Range = .{ .min = s.virtual_address, .max = @as(u64, s.virtual_address) + s.virtual_size };
        if (!v.contains(voff)) continue;
        if (s.flags.MEM_WRITE) return null;
        end = @min(end, v.max);
        const size: u64 = if (s.flags.CNT_UNINITIALIZED_DATA) 0 else @min(s.size_of_raw_data, s.virtual_size);
        const foff: u64 = s.pointer_to_raw_data;
        // a file cut short does not say what the section holds
        if (foff + size > data.len) return null;
        const at = voff - v.min;
        return .{ .raw = bytes.clampedSlice(data, foff + @min(at, size), foff + @min(size, end - v.min)), .len = end - voff };
    }
    return null;
}

/// Adds `delta` to the addresses in `dst`, the bytes at `voff`.
fn relocate(info: *const BinInfo, data: []const u8, delta: u64, voff: u64, dst: []u8) void {
    const end = voff + dst.len;
    var it: tls.BaseRelocIterator = .{ .raw = info.data_dir_franges[@backingInt(format.DataDirectoryIndex.base_reloc)].of(data) };
    while (it.next()) |block| {
        // an address may start up to seven bytes before
        if (block.page_virt_off >= end or @as(u64, block.page_virt_off) + 0x1000 + 8 <= voff) continue;
        for (0..block.count()) |i| {
            const reloc = block.entry(i);
            const size: usize = switch (@as(u4, @intCast(reloc >> 12))) {
                format.BaseRelocKind.dir64 => 8,
                format.BaseRelocKind.highlow => 4,
                else => continue,
            };
            const at = @as(u64, block.page_virt_off) + (reloc & 0x0fff);
            if (at >= end or at + size <= voff) continue;
            const foff = info.foffFromVoff(at);
            var buf: [8]u8 = undefined;
            if (size == 8) {
                std.mem.writeInt(u64, &buf, (bytes.readAt(u64, data, foff) orelse continue) +% delta, .little);
            } else {
                std.mem.writeInt(u32, buf[0..4], (bytes.readAt(u32, data, foff) orelse continue) +% @as(u32, @truncate(delta)), .little);
            }
            for (buf[0..size], 0..) |b, k| {
                const a = at + k;
                if (a >= voff and a < end) dst[@intCast(a - voff)] = b;
            }
        }
    }
}
