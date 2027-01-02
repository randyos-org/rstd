//! PDB's hashes and its serialized hash tables (the named streams, the
//! type hash adjustments). Ported from the RAD Debugger's `pdb/pdb.c`
//! (`pdb_hash_v1`, `pdb_crc32_from_string`) and `pdb/pdb_parse.c` (the
//! hash table readers) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const rstd = @import("rstd");
const bytes = rstd.bytes;

const Allocator = std.mem.Allocator;

/// PDB's string hash (`pdb_hash_v1`, after `LHashPbCb` in microsoft-pdb).
pub fn hashV1(s: []const u8) u32 {
    var result: u32 = 0;
    var i: usize = 0;
    while (i + 4 <= s.len) : (i += 4) result ^= std.mem.readInt(u32, s[i..][0..4], .little);
    if (s.len & 2 != 0) {
        result ^= std.mem.readInt(u16, s[i..][0..2], .little);
        i += 2;
    }
    if (s.len & 1 != 0) result ^= s[i];
    result |= 0x20202020;
    result ^= result >> 11;
    result ^= result >> 16;
    return result;
}

/// `pdb_crc32_from_string`.
pub fn crc32(s: []const u8) u32 {
    return std.hash.Crc32.hash(s);
}

/// A bucket of a serialized hash table, its key and value as bytes.
pub const Bucket = struct {
    key: []const u8,
    value: []const u8,
};

pub const ParseError = error{
    /// The table runs past the end of its bytes.
    OutOfBytes,
    /// Its counts or bit vectors disagree.
    Corrupted,
} || Allocator.Error;

/// The present entries of a serialized hash table, in bucket order
/// (`PDB_HashTableEntries`).
pub const Entries = struct {
    v: []Bucket,
    max: u32,
    /// The bytes the table took.
    read_bytes: u64,

    pub fn deinit(e: *Entries, gpa: Allocator) void {
        gpa.free(e.v);
        e.* = undefined;
    }
};

/// How an entry's key and value are read: the named streams' (a name in
/// the local data and a stream number) or the type hash adjustments' (two
/// `u32`s). The reference's `PDB_HashTableUnpackFunc`s.
pub const Unpack = enum { named_stream, two_u32 };

/// Reads a bit vector, its word count then its words: the bytes it took, 0
/// where it runs out. `pdb_read_bit_vector_string`.
fn readBitVector(data: []const u8, off: u64, words_out: *[]const u8) u64 {
    words_out.* = "";
    const count = bytes.readAt(u32, data, off) orelse return 0;
    const size = @as(u64, count) * 4;
    if (size > data.len - off - 4) return 0;
    words_out.* = data[@intCast(off + 4)..@intCast(off + 4 + size)];
    return 4 + size;
}

fn word(words: []const u8, i: u64) u32 {
    return bytes.readAt(u32, words, i * 4) orelse 0;
}

/// Reads a serialized hash table. `pdb_hash_table_entries_from_data`.
pub fn entriesFromData(gpa: Allocator, data: []const u8, has_local_data: bool, unpack: Unpack) ParseError!Entries {
    var cursor: u64 = 0;
    var local: []const u8 = "";
    if (has_local_data) {
        const size = bytes.readAt(u32, data, 0) orelse return error.OutOfBytes;
        cursor = 4;
        if (size > data.len - cursor) return error.OutOfBytes;
        local = data[4..][0..size];
        cursor += size;
    }
    const count = bytes.readAt(u32, data, cursor) orelse return error.OutOfBytes;
    const max = bytes.readAt(u32, data, cursor + 4) orelse return error.OutOfBytes;
    cursor += 8;
    var present: []const u8 = "";
    var deleted: []const u8 = "";
    const present_size = readBitVector(data, cursor, &present);
    if (present_size == 0) return error.OutOfBytes;
    cursor += present_size;
    const deleted_size = readBitVector(data, cursor, &deleted);
    if (deleted_size == 0) return error.OutOfBytes;
    cursor += deleted_size;

    // PDB/include/map.h, cdrLoadMax
    const load_max = @as(u64, max) * 2 / 3 + 1;
    const word_count = (@as(u64, max) + 31) / 32;
    if (count >= max or count >= load_max or present.len / 4 > word_count or deleted.len / 4 > word_count) return error.Corrupted;
    var present_count: u64 = 0;
    for (0..@max(present.len, deleted.len) / 4) |i| {
        const p = word(present, i);
        const d = word(deleted, i);
        if (p & d != 0) return error.Corrupted;
        if (i + 1 == word_count and max % 32 != 0 and ((p | d) >> @intCast(max % 32)) != 0) return error.Corrupted;
        present_count += @popCount(p);
    }
    if (present_count != count) return error.Corrupted;
    if (count > data.len - cursor) return error.OutOfBytes;

    const v = try gpa.alloc(Bucket, count);
    errdefer gpa.free(v);
    for (v) |*e| {
        const k = bytes.readAt(u32, data, cursor) orelse return error.Corrupted;
        if (bytes.readAt(u32, data, cursor + 4) == null) return error.Corrupted;
        const value = data[@intCast(cursor + 4)..@intCast(cursor + 8)];
        switch (unpack) {
            .two_u32 => e.* = .{ .key = data[@intCast(cursor)..@intCast(cursor + 4)], .value = value },
            .named_stream => {
                if (k >= local.len) return error.Corrupted;
                const name = bytes.cstrAt(local, k);
                // the name must end inside the local data
                if (name.len == local.len - k) return error.Corrupted;
                e.* = .{ .key = name, .value = value };
            },
        }
        cursor += 8;
    }
    return .{ .v = v, .max = max, .read_bytes = cursor };
}

/// A type hash adjustment: a name in the string table and the type it
/// names (`PDB_HashAdj`).
pub const HashAdj = struct {
    name_off: u32,
    type_id: u32,
};

/// `pdb_hash_adj_array_from_data`; empty where the table does not read.
pub fn hashAdjsFromData(gpa: Allocator, data: []const u8) Allocator.Error![]HashAdj {
    var entries = entriesFromData(gpa, data, false, .two_u32) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return gpa.alloc(HashAdj, 0),
    };
    defer entries.deinit(gpa);
    const out = try gpa.alloc(HashAdj, entries.v.len);
    for (out, entries.v) |*a, e| a.* = .{
        .name_off = bytes.readAt(u32, e.key, 0).?,
        .type_id = bytes.readAt(u32, e.value, 0).?,
    };
    return out;
}
