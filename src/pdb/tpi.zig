//! TPI and IPI, the type and id streams: their headers, leaf ranges and
//! hash chains. Ported from the RAD Debugger's `pdb/pdb_parse.c`
//! (`pdb_tpi_header_from_data`, `pdb_tpi_from_data`,
//! `pdb_tpi_hash_from_data`, `pdb_leaf_data_from_tpi`,
//! `pdb_extract_type_server_info`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("../debug/pdb/format.zig");
const hash = @import("../debug/pdb/hash.zig");
const msf = @import("../debug/pdb/msf.zig");
const info = @import("../debug/pdb/info.zig");

const Allocator = std.mem.Allocator;

/// TPI's header, which IPI shares (`PDB_TpiHeader`).
pub const Header = std.pdb.IpiStreamHeader;

/// The header of a TPI or IPI stream, null where it is not one of version
/// 8.0 or its header is too short. `pdb_tpi_header_from_data`.
pub fn header(data: []const u8) ?Header {
    const h = bytes.readAt(Header, data, 0) orelse return null;
    if (@backingInt(h.version) != format.tpi_version_impv80 or h.header_size < @sizeOf(Header)) return null;
    return h;
}

/// `PDB_TpiParsed`.
pub const Tpi = struct {
    data: []const u8 = "",
    leaf_first: u64 = 0,
    leaf_opl: u64 = 0,
    itype_first: u32 = 0,
    itype_opl: u32 = 0,
    hash_sn: msf.StreamNumber = msf.invalid_stream,
    hash_sn_aux: msf.StreamNumber = msf.invalid_stream,
    hash_key_size: u32 = 0,
    hash_bucket_count: u32 = 0,
    hash_vals_off: u32 = 0,
    hash_vals_size: u32 = 0,
    itype_off: u32 = 0,
    itype_size: u32 = 0,
    hash_adj_off: u32 = 0,
    hash_adj_size: u32 = 0,

    /// `pdb_tpi_from_data`; empty where the stream is not one.
    pub fn init(data: []const u8) Tpi {
        const h = header(data) orelse return .{};
        const leaf_first = @min(h.header_size, data.len);
        return .{
            .data = data,
            .leaf_first = leaf_first,
            .leaf_opl = @min(leaf_first + h.type_record_bytes, data.len),
            .itype_first = h.type_index_begin,
            .itype_opl = h.type_index_end,
            .hash_sn = h.hash_stream_index,
            .hash_sn_aux = h.hash_aux_stream_index,
            .hash_key_size = h.hash_key_size,
            .hash_bucket_count = h.num_hash_buckets,
            .hash_vals_off = @bitCast(h.hash_value_buffer_offset),
            .hash_vals_size = h.hash_value_buffer_length,
            .itype_off = @bitCast(h.index_offset_buffer_offset),
            .itype_size = h.index_offset_buffer_length,
            .hash_adj_off = @bitCast(h.hash_adj_buffer_offset),
            .hash_adj_size = h.hash_adj_buffer_length,
        };
    }

    /// The leaf records' bytes. `pdb_leaf_data_from_tpi`.
    pub fn leafData(t: *const Tpi) []const u8 {
        return bytes.clampedSlice(t.data, t.leaf_first, t.leaf_opl);
    }
};

/// The type index range and leaf byte range of a type server's stream, read
/// from its header alone. `pdb_extract_type_server_info`.
pub fn typeServerInfo(gpa: Allocator, raw_msf: []const u8, st: *const msf.RawStreamTable, sn: msf.StreamNumber) msf.Error!?struct { ti: bytes.Range, leaf: bytes.Range } {
    if (sn >= st.streams.len) return null;
    const data = try st.streamData(gpa, raw_msf, sn, .{ .max = @sizeOf(Header) });
    defer gpa.free(data);
    const h = header(data) orelse return null;
    const leaf_opl = @as(u64, h.header_size) + h.type_record_bytes;
    if (leaf_opl > st.streams[sn].size) return null;
    return .{ .ti = .{ .min = h.type_index_begin, .max = h.type_index_end }, .leaf = .{ .min = h.header_size, .max = leaf_opl } };
}

/// The hash chains of a TPI or IPI: each bucket's type indices, the hash
/// adjustments' types first (`PDB_TpiHashParsed`). The reference keeps
/// blocks of 13; here each bucket is one slice.
pub const TpiHash = struct {
    /// The type indices of bucket `i`: `items[starts[i]..starts[i + 1]]`.
    items: []u32 = &.{},
    starts: []u32 = &.{},
    bucket_count: u32 = 0,
    bucket_mask: u32 = 0,

    /// `pdb_tpi_hash_from_data`, on the hash stream's bytes.
    pub fn init(gpa: Allocator, strtbl: *const info.Strtbl, tpi: *const Tpi, data: []const u8) Allocator.Error!TpiHash {
        const stride = tpi.hash_key_size;
        const bucket_count = tpi.hash_bucket_count;
        if (stride < 1 or stride > 8 or bucket_count == 0) return .{};
        const vals = bytes.clampedSlice(data, tpi.hash_vals_off, @as(u64, tpi.hash_vals_off) + tpi.hash_vals_size);
        const n = vals.len / stride;

        // count, then fill each bucket newest first, as the reference's
        // chains (each new type pushed at the front)
        const starts = try gpa.alloc(u32, @as(usize, bucket_count) + 1);
        errdefer gpa.free(starts);
        @memset(starts, 0);
        for (0..n) |i| {
            const b = bucketOf(vals, i, stride);
            if (b < bucket_count) starts[@intCast(b + 1)] += 1;
        }
        for (1..starts.len) |i| starts[i] += starts[i - 1];
        const items = try gpa.alloc(u32, starts[bucket_count]);
        errdefer gpa.free(items);
        const fill = try gpa.alloc(u32, bucket_count);
        defer gpa.free(fill);
        @memset(fill, 0);
        var i = n;
        while (i > 0) {
            i -= 1;
            const b = bucketOf(vals, i, stride);
            if (b >= bucket_count) continue;
            items[starts[@intCast(b)] + fill[@intCast(b)]] = tpi.itype_first + @as(u32, @intCast(i));
            fill[@intCast(b)] += 1;
        }
        const mask: u32 = if (std.math.isPowerOfTwo(bucket_count)) bucket_count - 1 else 0;
        var result: TpiHash = .{ .items = items, .starts = starts, .bucket_count = bucket_count, .bucket_mask = mask };

        // the adjustments pull the types they name to the front of their chain
        if (tpi.hash_adj_size != 0 and @as(u64, tpi.hash_adj_off) + tpi.hash_adj_size <= data.len) {
            const adjs = try hash.hashAdjsFromData(gpa, data[tpi.hash_adj_off..][0..tpi.hash_adj_size]);
            defer gpa.free(adjs);
            for (adjs) |adj| {
                const chain = result.bucket(result.bucketIndex(strtbl.stringFromOff(adj.name_off)));
                if (std.mem.findScalar(u32, chain, adj.type_id)) |at| {
                    std.mem.rotate(u32, chain[0 .. at + 1], at);
                }
            }
        }
        return result;
    }

    fn bucketOf(vals: []const u8, i: usize, stride: u32) u64 {
        var v: u64 = 0;
        for (0..stride) |k| v |= @as(u64, vals[i * stride + k]) << @intCast(8 * k);
        return v;
    }

    pub fn deinit(h: *TpiHash, gpa: Allocator) void {
        gpa.free(h.items);
        gpa.free(h.starts);
        h.* = undefined;
    }

    /// The bucket a name hashes to.
    pub fn bucketIndex(h: *const TpiHash, name: []const u8) u32 {
        const v = hash.hashV1(name);
        return if (h.bucket_mask != 0) v & h.bucket_mask else v % h.bucket_count;
    }

    /// The type indices of bucket `i`, in chain order.
    pub fn bucket(h: *const TpiHash, i: u32) []u32 {
        return h.items[h.starts[i]..h.starts[i + 1]];
    }
};
