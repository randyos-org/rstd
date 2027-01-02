//! `MVAR`'s value deltas, as FreeType 2.14.3 reads and applies them
//! (`src/truetype/ttgxvar.c` `ft_var_load_mvar`, `tt_apply_mvar`): a table
//! FreeType rejects is not used, and a value takes the last nonzero delta
//! of its records.

const std = @import("std");
const rstd = @import("rstd");
const ItemStore = rstd.rgl.font.hint.vary.ItemStore;
const Cursor = rstd.rgl.font.hint.vary.packed_data.Cursor;

const Allocator = std.mem.Allocator;
const Mvar = @This();

/// The value tags the TrueType loader reads.
pub const Tag = enum(u32) {
    /// `OS/2`'s `sTypoAscender`.
    hasc = tag("hasc"),
    /// `OS/2`'s `sTypoDescender`.
    hdsc = tag("hdsc"),
    _,
};

const Record = struct { tag: Tag, index: ItemStore.Index };

store: ItemStore,
records: []Record,

fn tag(comptime s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

/// The table, or null if FreeType would reject it.
pub fn init(allocator: Allocator, table: []const u8, axis_count: u16) Allocator.Error!?Mvar {
    var c: Cursor = .{ .data = table };
    // version, reserved and the record size, which FreeType takes as 8
    if (c.left() < 12 or c.ushort() != 1) return null;
    c.seek(8);
    const count = c.ushort();
    const store_offset = c.ushort();
    var store = ItemStore.init(allocator, table, store_offset, axis_count) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidTable => return null,
    };
    errdefer store.deinit(allocator);
    if (c.left() < 8 * @as(usize, count)) {
        store.deinit(allocator);
        return null;
    }
    const records = try allocator.alloc(Record, count);
    for (records) |*r| {
        r.tag = @fromBackingInt(@intCast(c.ulong()));
        r.index = .{ .outer = c.ushort(), .inner = c.ushort() };
        if (r.index.outer == 0xFFFF and r.index.inner == 0xFFFF) continue;
        if (r.index.outer >= store.data.len or r.index.inner >= store.data[r.index.outer].item_count) {
            allocator.free(records);
            store.deinit(allocator);
            return null;
        }
    }
    return .{ .store = store, .records = records };
}

pub fn deinit(m: *Mvar, allocator: Allocator) void {
    allocator.free(m.records);
    m.store.deinit(allocator);
}

/// The value `t`, `unmodified` in the font, at `coords`.
pub fn value(m: *const Mvar, t: Tag, unmodified: i16, coords: []const i32) i16 {
    var v = unmodified;
    for (m.records) |r| {
        if (r.tag != t) continue;
        const d = m.store.delta(r.index, coords);
        // FreeType adds the delta as an `FT_Short`
        if (d != 0) v = unmodified +% @as(i16, @truncate(d));
    }
    return v;
}
