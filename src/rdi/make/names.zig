//! The name maps a bake builds: (name, index) pairs hashed into slots,
//! each slot sorted by name and then by index, highest first. Ported from
//! the RAD Debugger's `lib_rdi_make/rdi_make.c` ("Deduplicated Name Map
//! Baking Map") at d33d0a49 (MIT; Epic Games Tools). A slot is an array
//! list here rather than a chunk list.

const std = @import("std");
const format = @import("../format.zig");
const sorting = @import("sorting.zig");
const lanes = @import("lanes.zig");

const Allocator = std.mem.Allocator;

/// `RDIM_BakeName`.
pub const BakeName = struct {
    string: []const u8 = "",
    hash: u64 = 0,
    idx: u64 = 0,
};

/// `RDIM_BakeNameMap`.
pub const NameMap = struct {
    slots: []std.ArrayList(BakeName),
};

/// `rdim_bake_name_map_make`; a map of no slots takes no names.
pub fn nameMapMake(arena: Allocator, slots_count: u64) Allocator.Error!NameMap {
    const slots = try arena.alloc(std.ArrayList(BakeName), @intCast(slots_count));
    @memset(slots, .empty);
    return .{ .slots = slots };
}

/// `rdim_bake_name_map_insert`: adds (`string`, `idx`) unless `string` is
/// empty.
pub fn nameMapInsert(arena: Allocator, map: *NameMap, string: []const u8, idx: u64) Allocator.Error!void {
    if (string.len == 0 or map.slots.len == 0) return;
    const hash = format.hash(string);
    try map.slots[@intCast(hash % map.slots.len)].append(arena, .{ .string = string, .hash = hash, .idx = idx });
}

/// `rdim_bake_name_is_before`.
fn nameIsBefore(_: void, a: BakeName, b: BakeName) bool {
    return switch (std.mem.order(u8, a.string, b.string)) {
        .lt => true,
        .gt => false,
        .eq => a.idx > b.idx,
    };
}

fn nameEql(a: BakeName, b: BakeName) bool {
    return a.idx == b.idx and std.mem.eql(u8, a.string, b.string);
}

const SortSlots = struct {
    slots: []std.ArrayList(BakeName),

    fn run(ctx: SortSlots, i: usize) void {
        const slot = &ctx.slots[i];
        slot.items.len = sorting.sortUnique(BakeName, slot.items, nameIsBefore, nameEql);
    }
};

/// `rdim_bake_name_chunk_list_sorted_from_unsorted` on every slot.
pub fn sortSlots(map: *NameMap, thread_count: usize) void {
    lanes.forEach(thread_count, map.slots.len, SortSlots{ .slots = map.slots }, SortSlots.run);
}

/// The match lists of a sorted slot: each distinct name and the indices
/// it maps to, in slot order, as the bake walks a slot.
pub const MatchIterator = struct {
    items: []const BakeName,
    pos: usize = 0,

    pub const Match = struct {
        string: []const u8,
        names: []const BakeName,
    };

    pub fn next(it: *MatchIterator) ?Match {
        if (it.pos >= it.items.len) return null;
        const first = it.pos;
        const string = it.items[first].string;
        it.pos += 1;
        while (it.pos < it.items.len and std.mem.eql(u8, it.items[it.pos].string, string)) it.pos += 1;
        return .{ .string = string, .names = it.items[first..it.pos] };
    }
};
