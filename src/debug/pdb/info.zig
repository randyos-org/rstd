//! The PDB info stream: its version, GUID and age, its named streams and
//! its features; and the string table (`/names`). Ported from the RAD
//! Debugger's `pdb/pdb_parse.c` (`pdb_info_parse_from_data`,
//! `pdb_info_from_data`, `pdb_named_stream_table_from_info`,
//! `pdb_strtbl_*`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../../bytes.zig");
const format = @import("format.zig");
const hash = @import("hash.zig");
const msf = @import("msf.zig");
const Guid = @import("../../pe/format.zig").Guid;

const Allocator = std.mem.Allocator;

/// The info stream's header and what follows it (`PDB_InfoParse`).
pub const InfoParse = struct {
    version: u32 = 0,
    time_stamp: u32 = 0,
    age: u32 = 0,
    guid: Guid = std.mem.zeroes(Guid),
    extra_info: []const u8 = "",
};

/// `pdb_info_parse_from_data`; a version of 0 where the stream is not one.
pub fn infoParse(data: []const u8) InfoParse {
    const version = bytes.readAt(u32, data, 0) orelse return .{};
    const time = bytes.readAt(u32, data, 4) orelse return .{};
    const age = bytes.readAt(u32, data, 8) orelse return .{};
    var cursor: u64 = 12;
    const has_guid = switch (version) {
        format.InfoVersion.vc2, format.InfoVersion.vc4, format.InfoVersion.vc41, format.InfoVersion.vc50, format.InfoVersion.vc98 => false,
        format.InfoVersion.vc70_dep, format.InfoVersion.vc70, format.InfoVersion.vc80, format.InfoVersion.vc110, format.InfoVersion.vc140 => true,
        else => return .{},
    };
    var guid = std.mem.zeroes(Guid);
    if (has_guid) {
        guid = bytes.readAt(Guid, data, cursor) orelse return .{};
        cursor += @sizeOf(Guid);
    }
    return .{ .version = version, .time_stamp = time, .age = age, .guid = guid, .extra_info = data[@intCast(cursor)..] };
}

/// A named stream (`PDB_InfoNode`).
pub const NamedStream = struct {
    name: []const u8,
    sn: msf.StreamNumber,
};

/// The info stream read (`PDB_Info`).
pub const Info = struct {
    version: u32 = 0,
    time_stamp: u32 = 0,
    age: u32 = 0,
    auth_guid: Guid = std.mem.zeroes(Guid),
    features: format.FeatureFlags = .{},
    named_streams: []NamedStream = &.{},

    /// `pdb_info_from_data`; names point into `data`.
    pub fn init(gpa: Allocator, data: []const u8) Allocator.Error!Info {
        const p = infoParse(data);
        if (p.version == 0) return .{};
        var result: Info = .{ .version = p.version, .time_stamp = p.time_stamp, .age = p.age, .auth_guid = p.guid };
        var entries = hash.entriesFromData(gpa, p.extra_info, true, .named_stream) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return result,
        };
        defer entries.deinit(gpa);
        const named = try gpa.alloc(NamedStream, entries.v.len);
        for (named, entries.v) |*n, e| n.* = .{ .name = e.key, .sn = @truncate(bytes.readAt(u32, e.value, 0).?) };
        result.named_streams = named;
        var off = entries.read_bytes;
        while (bytes.readAt(u32, p.extra_info, off)) |sig| : (off += 4) {
            switch (sig) {
                format.FeatureSig.vc140 => result.features.has_id_stream = true,
                format.FeatureSig.no_type_merge => result.features.no_type_merge = true,
                format.FeatureSig.minimal_debug_info => result.features.minimal_dbg_info = true,
                else => {},
            }
        }
        return result;
    }

    pub fn deinit(info: *Info, gpa: Allocator) void {
        gpa.free(info.named_streams);
        info.* = undefined;
    }

    /// The stream of the given name, `msf.invalid_stream` where there is none.
    /// `pdb_named_stream_table_from_info`.
    pub fn namedStream(info: *const Info, name: []const u8) msf.StreamNumber {
        for (info.named_streams) |n| {
            if (std.mem.eql(u8, n.name, name)) return n.sn;
        }
        return msf.invalid_stream;
    }
};

/// The string table, `/names` (`PDB_Strtbl`).
pub const Strtbl = struct {
    data: []const u8 = "",
    bucket_count: u32 = 0,
    strblock_min: u32 = 0,
    strblock_max: u32 = 0,
    buckets_min: u32 = 0,
    buckets_max: u32 = 0,

    /// `pdb_strtbl_from_data`; empty where the stream is not one.
    pub fn init(data: []const u8) Strtbl {
        if (bytes.readAt(u32, data, 0) != format.string_table_magic or bytes.readAt(u32, data, 4) != 1) return .{};
        const strblock_size = bytes.readAt(u32, data, 8) orelse 0;
        const strblock_off: u64 = 12;
        const bucket_count_off = strblock_off + strblock_size;
        const bucket_count = bytes.readAt(u32, data, bucket_count_off) orelse 0;
        const buckets_off = bucket_count_off + 4;
        const buckets_size = @as(u64, bucket_count) * 4;
        if (buckets_off + buckets_size > data.len) return .{};
        return .{
            .data = data,
            .bucket_count = bucket_count,
            .strblock_min = @intCast(strblock_off),
            .strblock_max = @intCast(strblock_off + strblock_size),
            .buckets_min = @intCast(buckets_off),
            .buckets_max = @intCast(buckets_off + buckets_size),
        };
    }

    /// The string at `off` in the string block. `pdb_strtbl_string_from_off`.
    pub fn stringFromOff(t: *const Strtbl, off: u32) []const u8 {
        const at = @min(@as(u64, t.strblock_min) + off, t.strblock_max);
        return bytes.cstrAt(t.data[0..t.strblock_max], at);
    }

    /// The string of bucket `idx`. `pdb_strtbl_string_from_index`.
    pub fn stringFromIndex(t: *const Strtbl, idx: u32) []const u8 {
        if (idx >= t.bucket_count) return "";
        return t.stringFromOff(bytes.readAt(u32, t.data, t.buckets_min + @as(u64, idx) * 4).?);
    }

    /// The bucket holding `s`, null where none does.
    /// `pdb_strtbl_off_from_string`, which wraps at `buckets_max` where the
    /// bucket count is meant, and takes an empty string for an empty bucket
    /// where LLD puts one (at offset 1); an empty bucket holds offset 0.
    pub fn indexFromString(t: *const Strtbl, s: []const u8) ?u32 {
        if (t.bucket_count == 0) return null;
        const best = hash.hashV1(s) % t.bucket_count;
        var i = best;
        while (true) {
            const off = bytes.readAt(u32, t.data, t.buckets_min + @as(u64, i) * 4).?;
            if (off == 0) return null;
            if (std.mem.eql(u8, t.stringFromOff(off), s)) return i;
            i = (i + 1) % t.bucket_count;
            if (i == best) return null;
        }
    }
};
