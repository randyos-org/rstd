//! The global and public symbol indices (GSI and PSI): 4096 hash buckets
//! of offsets into the symbol record stream. Ported from the RAD
//! Debugger's `pdb/pdb_parse.c` (`pdb_gsi_from_data`,
//! `pdb_gsi_symbol_from_string`) at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const bytes = @import("../bytes.zig");
const format = @import("../debug/pdb/format.zig");
const hash = @import("../debug/pdb/hash.zig");

const Allocator = std.mem.Allocator;

pub const bucket_count = 4096;
/// The serialized table has one more slot, padding at its start.
const slot_count = bucket_count + 1;

/// `PDB_GsiParsed`: each bucket's offsets into the symbol record stream.
pub const Gsi = struct {
    /// The offsets of bucket `i`: `offs[starts[i]..starts[i + 1]]`.
    offs: []u32 = &.{},
    starts: []u32 = &.{},

    pub const Error = error{
        /// The bucket offsets go back past the hash records.
        CorruptedGsi,
    } || Allocator.Error;

    /// `pdb_gsi_from_data`; empty where the stream is not a GSI. For the
    /// public symbols' stream, pass its bytes past `format.PsiHeader`.
    pub fn init(gpa: Allocator, data: []const u8) Error!Gsi {
        const h = bytes.readAt(format.GsiHeader, data, 0) orelse return .{};
        if (h.signature != format.gsi_signature_basic or h.version != format.gsi_version_v70 or h.bucket_data_size == 0) return .{};
        const records_off: u64 = @sizeOf(format.GsiHeader);
        const bitmask_words = (slot_count + 31) / 32;
        const bitmask_off = records_off + h.hash_record_arr_size;
        const offsets_off = bitmask_off + bitmask_words * 4;
        if (offsets_off > data.len) return .{};

        // each slot's offset into the hash records, the empty ones unset
        var unpacked: [slot_count]u32 = @splat(0xffff_ffff);
        var packed_i: u64 = 0;
        for (0..slot_count) |slot| {
            const w = bytes.readAt(u32, data, bitmask_off + (slot / 32) * 4).?;
            if ((w >> @intCast(slot % 32)) & 1 == 0) continue;
            unpacked[slot] = bytes.readAt(u32, data, offsets_off + packed_i * 4) orelse return error.CorruptedGsi;
            packed_i += 1;
        }

        const record_count: u32 = @intCast(h.hash_record_arr_size / @sizeOf(format.GsiHashRecord));
        const offs = try gpa.alloc(u32, record_count);
        errdefer gpa.free(offs);
        // offsets are stored plus one
        for (offs, 0..) |*o, r| o.* = bytes.readAt(format.GsiHashRecord, data, records_off + r * @sizeOf(format.GsiHashRecord)).?.symbol_off -% 1;

        // slot i is bucket i, its records up to the next filled slot's; the
        // "12" is a record's in-memory size in microsoft-pdb. The reference
        // skips slot 0, which loses bucket 0's symbols.
        const starts = try gpa.alloc(u32, bucket_count + 1);
        errdefer gpa.free(starts);
        var next = record_count;
        var i: usize = slot_count;
        while (i > 0) {
            i -= 1;
            if (unpacked[i] != 0xffff_ffff) {
                const n = unpacked[i] / 12;
                if (n > next) return error.CorruptedGsi;
                next = n;
            }
            starts[i] = next;
        }
        return .{ .offs = offs, .starts = starts };
    }

    pub fn deinit(g: *Gsi, gpa: Allocator) void {
        gpa.free(g.offs);
        gpa.free(g.starts);
        g.* = undefined;
    }

    /// The symbol offsets of bucket `i`.
    pub fn bucket(g: *const Gsi, i: usize) []const u32 {
        if (g.starts.len == 0) return &.{};
        return g.offs[g.starts[i]..g.starts[i + 1]];
    }

    /// Reads a symbol record's name from its kind and its bytes after the
    /// header; CodeView's `nameFromSymbol` (`cv_name_from_symbol`).
    pub const NameFn = *const fn (kind: u16, raw: []const u8) []const u8;

    /// The offset in `symbol_data` of the symbol named `name`, null where
    /// none is. `pdb_gsi_symbol_from_string`.
    pub fn symbolFromName(g: *const Gsi, symbol_data: []const u8, name: []const u8, name_fn: NameFn) ?u32 {
        if (g.starts.len == 0) return null;
        for (g.bucket(hash.hashV1(name) % bucket_count)) |off| {
            const size = bytes.readAt(u16, symbol_data, off) orelse continue;
            const kind = bytes.readAt(u16, symbol_data, @as(u64, off) + 2) orelse continue;
            if (size < 2) continue;
            const raw = bytes.clampedSlice(symbol_data, @as(u64, off) + 4, @as(u64, off) + 2 + size);
            if (std.mem.eql(u8, name_fn(kind, raw), name)) return off;
        }
        return null;
    }
};
