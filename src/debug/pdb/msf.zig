//! MSF, the multi-stream container a PDB is: pages, the stream directory,
//! and each stream's bytes put back together. Ported from the RAD
//! Debugger's `msf/msf.h`, `msf/msf.c` and `msf/msf_parse.c` at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;

const Allocator = std.mem.Allocator;
const Range = bytes.Range;

pub const StreamNumber = u16;
pub const invalid_stream: StreamNumber = 0xffff;
pub const deleted_stream_stamp: u32 = 0xffff_ffff;

pub const msf20_magic = "Microsoft C/C++ program database 2.00\r\n\x1aJG\x00\x00";
pub const msf70_magic = std.pdb.SuperBlock.expect_magic;

/// `MSF_Header20`, after its magic number.
const Header20 = extern struct {
    page_size: u32 align(1),
    active_fpm: u16 align(1),
    page_count: u16 align(1),
    stream_table_size: u32 align(1),
    unknown: u32 align(1),
    root_pn: u16 align(1),
};

pub fn checkMagic20(data: []const u8) bool {
    return std.mem.startsWith(u8, data, msf20_magic);
}

pub fn checkMagic70(data: []const u8) bool {
    return std.mem.startsWith(u8, data, msf70_magic);
}

pub const Error = error{
    /// Neither MSF 2.0's magic number nor 7.0's.
    NotMsf,
    /// The header or the stream directory runs past the end of the file.
    TruncatedMsf,
    /// A stream's page is past the end of the file.
    StreamPastEnd,
} || Allocator.Error;

/// The stream directory: each stream's size and pages (`MSF_RawStreamTable`).
pub const RawStreamTable = struct {
    total_page_count: u64,
    /// 2 for MSF 2.0, 4 for 7.0.
    index_size: u64,
    page_size: u64,
    /// The directory's bytes, which hold the page numbers.
    directory: []u8,
    streams: []RawStream,

    pub const RawStream = struct {
        size: u64,
        page_count: u64,
        /// Where its page numbers start in the directory.
        indices_off: u64,
    };

    /// Reads the stream directory. `msf_raw_stream_table_from_data`; where the
    /// reference gives up on a page past the end, this is an error.
    pub fn init(gpa: Allocator, data: []const u8) Error!RawStreamTable {
        const index_size: u32 = if (checkMagic20(data)) 2 else if (checkMagic70(data)) 4 else return error.NotMsf;
        var page_size_raw: u32 = 0;
        var page_count_raw: u32 = 0;
        var dir_size_raw: u32 = 0;
        // the super map is one page number in 2.0, an array of them in 7.0
        var super_map_off: u64 = 0;
        var map_skip: u64 = 0;
        if (index_size == 2) {
            const h = bytes.readAt(Header20, data, msf20_magic.len) orelse return error.TruncatedMsf;
            page_size_raw = h.page_size;
            page_count_raw = h.page_count;
            dir_size_raw = h.stream_table_size;
            // MSF 2.0 lists the directory's pages in the header itself
            super_map_off = 0;
            map_skip = msf20_magic.len + @offsetOf(Header20, "root_pn");
        } else {
            const h = bytes.readAt(std.pdb.SuperBlock, data, 0) orelse return error.TruncatedMsf;
            page_size_raw = h.block_size;
            page_count_raw = h.num_blocks;
            dir_size_raw = h.num_directory_bytes;
            super_map_off = @offsetOf(std.pdb.SuperBlock, "block_map_addr");
        }
        const page_size: u64 = @min(page_size_raw, data.len);
        if (page_size == 0) return error.TruncatedMsf;
        const page_count: u64 = @min(page_count_raw, std.math.divCeil(u64, data.len, page_size) catch unreachable);
        const dir_size: u64 = @min(dir_size_raw, data.len);
        const dir_pages = std.math.divCeil(u64, dir_size, page_size) catch unreachable;
        const map_size = dir_pages * index_size;
        const map_pages = std.math.divCeil(u64, map_size, page_size) catch unreachable;

        // no larger than `data`
        const directory = try gpa.alloc(u8, @intCast(dir_size));
        errdefer gpa.free(directory);
        var out: u64 = 0;
        const per_map_page = (page_size - map_skip) / index_size;
        // more map pages than `usize` counts: no file in memory has them
        for (0..std.math.cast(usize, map_pages) orelse return error.TruncatedMsf) |i| {
            // in 2.0 the one "map page" is the header page, read from map_skip
            const map_page: u64 = if (index_size == 2) 0 else bytes.readAt(u32, data, super_map_off + 4 * i) orelse return error.TruncatedMsf;
            if (map_page >= page_count) return error.TruncatedMsf;
            const remaining_pages = std.math.divCeil(u64, dir_size - out, page_size) catch unreachable;
            const n = @min(per_map_page, remaining_pages);
            // no more than a page holds
            for (0..@intCast(n)) |j| {
                const at = map_page * page_size + map_skip + j * index_size;
                const page: u64 = if (index_size == 4) bytes.readAt(u32, data, at) orelse return error.TruncatedMsf else bytes.readAt(u16, data, at) orelse return error.TruncatedMsf;
                if (page >= page_count) return error.TruncatedMsf;
                const copy = @min(page_size, dir_size - out);
                const src = bytes.clampedSlice(data, page * page_size, page * page_size + copy);
                if (src.len != copy) return error.TruncatedMsf;
                @memcpy(directory[@intCast(out)..][0..@intCast(copy)], src);
                out += copy;
            }
        }
        if (dir_size < 4) return error.TruncatedMsf;

        const count_raw = bytes.readAt(u32, directory, 0).?;
        const entry_size: u64 = if (index_size == 2) 8 else 4;
        const count = @min(count_raw, (dir_size - 4) / entry_size);
        const streams = try gpa.alloc(RawStream, @intCast(count));
        errdefer gpa.free(streams);
        var entry_cursor: u64 = 4;
        var index_cursor: u64 = 4 + count * entry_size;
        for (streams) |*s| {
            var size_raw: u64 = bytes.readAt(u32, directory, entry_cursor).?;
            if (size_raw == deleted_stream_stamp) size_raw = 0;
            const pages_raw = std.math.divCeil(u64, size_raw, page_size) catch unreachable;
            const pages_max = (dir_size -| index_cursor) / index_size;
            const pages = @min(pages_raw, pages_max);
            s.* = .{ .size = @min(size_raw, pages * page_size), .page_count = pages, .indices_off = index_cursor };
            entry_cursor += entry_size;
            index_cursor += pages * index_size;
        }
        return .{
            .total_page_count = page_count,
            .index_size = index_size,
            .page_size = page_size,
            .directory = directory,
            .streams = streams,
        };
    }

    pub fn deinit(st: *RawStreamTable, gpa: Allocator) void {
        gpa.free(st.directory);
        gpa.free(st.streams);
        st.* = undefined;
    }

    fn pageNumber(st: *const RawStreamTable, s: RawStream, i: u64) u64 {
        const at = s.indices_off + i * st.index_size;
        return if (st.index_size == 4) bytes.readAt(u32, st.directory, at).? else bytes.readAt(u16, st.directory, at).?;
    }

    /// A stream's size, 0 for a missing one. `msf_size_from_stream_number`.
    pub fn streamSize(st: *const RawStreamTable, sn: StreamNumber) u64 {
        return if (sn < st.streams.len) st.streams[sn].size else 0;
    }

    /// The bytes of `range` of stream `sn`, clamped to the stream, copied
    /// out of its pages; empty for a missing stream.
    /// `msf_data_from_stream_number_ex`; where the reference stops at a page
    /// past the end, this is an error.
    pub fn streamData(st: *const RawStreamTable, gpa: Allocator, data: []const u8, sn: StreamNumber, range: Range) Error![]u8 {
        if (sn >= st.streams.len or range.len() == 0) return gpa.alloc(u8, 0);
        const s = st.streams[sn];
        const lo = @min(range.min, s.size);
        const hi = @min(range.max, s.size);
        const out = try gpa.alloc(u8, @intCast(hi - lo));
        errdefer gpa.free(out);
        var done: u64 = 0;
        while (done < out.len) {
            const off = lo + done;
            const page_i = off / st.page_size;
            const in_page = off % st.page_size;
            // runs of consecutive pages are read at once
            const first = st.pageNumber(s, page_i);
            var last = first;
            var k = page_i;
            while (k + 1 < s.page_count and st.pageNumber(s, k + 1) == last + 1 and (k + 1 - page_i) * st.page_size < out.len - done + in_page) : (k += 1) last += 1;
            const n = @min(out.len - done, (last + 1 - first) * st.page_size - in_page);
            const src = bytes.clampedSlice(data, first * st.page_size + in_page, first * st.page_size + in_page + n);
            if (src.len != n) return error.StreamPastEnd;
            @memcpy(out[@intCast(done)..][0..@intCast(n)], src);
            done += n;
        }
        return out;
    }
};

/// Every stream of an MSF, read out (`MSF_Parsed`).
pub const Parsed = struct {
    streams: [][]u8,
    page_size: u64,
    page_count: u64,

    /// `msf_parsed_from_data`.
    pub fn init(gpa: Allocator, data: []const u8) Error!Parsed {
        var st: RawStreamTable = try .init(gpa, data);
        defer st.deinit(gpa);
        const streams = try gpa.alloc([]u8, st.streams.len);
        var n: usize = 0;
        errdefer {
            for (streams[0..n]) |s| gpa.free(s);
            gpa.free(streams);
        }
        while (n < streams.len) : (n += 1) {
            streams[n] = try st.streamData(gpa, data, @intCast(n), .{ .max = std.math.maxInt(u64) });
        }
        return .{ .streams = streams, .page_size = st.page_size, .page_count = st.total_page_count };
    }

    pub fn deinit(p: *Parsed, gpa: Allocator) void {
        for (p.streams) |s| gpa.free(s);
        gpa.free(p.streams);
        p.* = undefined;
    }

    /// A stream's bytes, empty for a missing one. `msf_data_from_stream`.
    pub fn stream(p: *const Parsed, sn: StreamNumber) []const u8 {
        return if (sn < p.streams.len) p.streams[sn] else "";
    }
};
