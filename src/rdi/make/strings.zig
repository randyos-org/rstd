//! The deduplicated string map a bake builds: strings hashed into slots,
//! each slot sorted, and a string's index its place in that order. Ported
//! from the RAD Debugger's `lib_rdi_make/rdi_make.c` (string helpers and
//! "Deduplicated String Baking Map") at d33d0a49 (MIT; Epic Games Tools).
//! A slot is an array list here rather than a chunk list.

const std = @import("std");
const format = @import("../format.zig");
const sorting = @import("sorting.zig");
const lanes = @import("lanes.zig");

const Allocator = std.mem.Allocator;

/// `rdim_lower_from_str8`.
pub fn lowerFromStr8(arena: Allocator, string: []const u8) Allocator.Error![]u8 {
    const result = try arena.alloc(u8, string.len);
    for (result, string) |*d, c| d.* = std.ascii.toLower(c);
    return result;
}

/// `rdim_normalized_from_path`: lower case, with forward slashes.
pub fn normalizedFromPath(arena: Allocator, path: []const u8) Allocator.Error![]u8 {
    const result = try lowerFromStr8(arena, path);
    for (result) |*c| {
        if (c.* == '\\') c.* = '/';
    }
    return result;
}

/// `RDIM_BakeString`.
pub const BakeString = struct {
    string: []const u8 = "",
    hash: u64 = 0,
};

/// `RDIM_BakeStringMapLoose`: the slots as strings are inserted.
pub const StringMapLoose = struct {
    slots: []std.ArrayList(BakeString),
};

/// `rdim_bake_string_map_loose_make`.
pub fn stringMapLooseMake(arena: Allocator, slots_count: u64) Allocator.Error!StringMapLoose {
    const slots = try arena.alloc(std.ArrayList(BakeString), @intCast(@max(slots_count, 1)));
    @memset(slots, .empty);
    return .{ .slots = slots };
}

/// `rdim_bake_string_map_loose_insert`: adds `string` unless it is empty
/// or already there.
pub fn stringMapLooseInsert(arena: Allocator, map: *StringMapLoose, string: []const u8) Allocator.Error!void {
    if (string.len == 0) return;
    const hash = format.hash(string);
    const slot = &map.slots[@intCast(hash % map.slots.len)];
    for (slot.items) |s| {
        if (std.mem.eql(u8, s.string, string)) return;
    }
    try slot.append(arena, .{ .string = string, .hash = hash });
}

/// `RDIM_BakeStringMapTight`: each slot sorted, and the index of each
/// slot's first string.
pub const StringMapTight = struct {
    slots: []const []const BakeString = &.{},
    /// `slots.len + 1` entries; the last is the total count.
    slots_base_idxs: []const u64 = &.{},
    total_count: u64 = 0,
};

fn stringIsBefore(_: void, a: BakeString, b: BakeString) bool {
    return std.mem.lessThan(u8, a.string, b.string);
}

fn stringEql(a: BakeString, b: BakeString) bool {
    return std.mem.eql(u8, a.string, b.string);
}

const SortSlots = struct {
    slots: []std.ArrayList(BakeString),

    fn run(ctx: SortSlots, i: usize) void {
        const slot = &ctx.slots[i];
        slot.items.len = sorting.sortUnique(BakeString, slot.items, stringIsBefore, stringEql);
    }
};

/// Sorts each slot (`rdim_bake_string_chunk_list_sorted_from_unsorted`)
/// and lays the slots out
/// (`rdim_bake_string_map_base_indices_from_map_loose`).
pub fn tightFromLoose(arena: Allocator, map: *StringMapLoose, thread_count: usize) Allocator.Error!StringMapTight {
    lanes.forEach(thread_count, map.slots.len, SortSlots{ .slots = map.slots }, SortSlots.run);
    const slots = try arena.alloc([]const BakeString, map.slots.len);
    const base = try arena.alloc(u64, map.slots.len + 1);
    var total: u64 = 0;
    for (map.slots, slots, 0..) |slot, *dst, i| {
        base[i] = total;
        dst.* = slot.items;
        total += slot.items.len;
    }
    base[map.slots.len] = total;
    return .{ .slots = slots, .slots_base_idxs = base, .total_count = total };
}

/// `rdim_bake_idx_from_string`: `string`'s index, counting from one; zero
/// for the empty string or one not in the map.
pub fn idxFromString(map: *const StringMapTight, string: []const u8) u32 {
    if (string.len == 0 or map.slots.len == 0) return 0;
    const hash = format.hash(string);
    const slot_idx: usize = @intCast(hash % map.slots.len);
    for (map.slots[slot_idx], 0..) |s, i| {
        if (s.hash == hash and std.mem.eql(u8, s.string, string)) {
            return @truncate(map.slots_base_idxs[slot_idx] + i + 1);
        }
    }
    return 0;
}
