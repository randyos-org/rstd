//! The deduplicated map of index runs (function parameter lists, name map
//! match lists) a bake builds, and their layout in the index runs section.
//! Ported from the RAD Debugger's `lib_rdi_make/rdi_make.c`
//! ("Deduplicated Index Run Baking Map") at d33d0a49 (MIT; Epic Games
//! Tools). A slot is an array list here rather than a chunk list.

const std = @import("std");
const sorting = @import("sorting.zig");
const lanes = @import("lanes.zig");

const Allocator = std.mem.Allocator;

/// `rdim_hash_from_idx_run`: djb2 over the indices.
pub fn hashFromIdxRun(idxes: []const u32) u64 {
    var hash: u64 = 5381;
    for (idxes) |v| hash = ((hash << 5) +% hash) +% v;
    return hash;
}

/// `RDIM_BakeIdxRun`: the indices are kept, not copied.
pub const BakeIdxRun = struct {
    hash: u64 = 0,
    idxes: []const u32 = &.{},
};

/// `RDIM_BakeIdxRunMapLoose`.
pub const IdxRunMapLoose = struct {
    slots: []std.ArrayList(BakeIdxRun),
    slots_idx_counts: []u64,
};

/// `rdim_bake_idx_run_map_loose_make`.
pub fn idxRunMapLooseMake(arena: Allocator, slots_count: u64) Allocator.Error!IdxRunMapLoose {
    const n: usize = @intCast(@max(slots_count, 1));
    const slots = try arena.alloc(std.ArrayList(BakeIdxRun), n);
    @memset(slots, .empty);
    const counts = try arena.alloc(u64, n);
    @memset(counts, 0);
    return .{ .slots = slots, .slots_idx_counts = counts };
}

/// `rdim_bake_idx_run_map_loose_insert`: adds the run unless it is empty
/// or already there; `idxes` must outlive the map.
pub fn idxRunMapLooseInsert(arena: Allocator, map: *IdxRunMapLoose, idxes: []const u32) Allocator.Error!void {
    if (idxes.len == 0) return;
    const hash = hashFromIdxRun(idxes);
    const slot_idx: usize = @intCast(hash % map.slots.len);
    const slot = &map.slots[slot_idx];
    for (slot.items) |r| {
        if (r.hash == hash and std.mem.eql(u32, r.idxes, idxes)) return;
    }
    try slot.append(arena, .{ .hash = hash, .idxes = idxes });
    map.slots_idx_counts[slot_idx] += idxes.len;
}

/// `RDIM_BakeIdxRunMap`: each slot sorted, and the place of each slot's
/// first index in the index runs section.
pub const IdxRunMap = struct {
    slots: []const []const BakeIdxRun = &.{},
    /// `slots.len + 1` entries; the last is the total index count.
    slots_base_idxs: []const u64 = &.{},
};

fn idxRunIsBefore(_: void, a: BakeIdxRun, b: BakeIdxRun) bool {
    return std.mem.lessThan(u32, a.idxes, b.idxes);
}

fn idxRunEql(a: BakeIdxRun, b: BakeIdxRun) bool {
    return std.mem.eql(u32, a.idxes, b.idxes);
}

const SortSlots = struct {
    map: *IdxRunMapLoose,

    fn run(ctx: SortSlots, i: usize) void {
        const slot = &ctx.map.slots[i];
        slot.items.len = sorting.sortUnique(BakeIdxRun, slot.items, idxRunIsBefore, idxRunEql);
        var n: u64 = 0;
        for (slot.items) |r| n += r.idxes.len;
        ctx.map.slots_idx_counts[i] = n;
    }
};

/// Sorts each slot (`rdim_bake_idx_run_chunk_list_sorted_from_unsorted`)
/// and lays the slots out, as the bake's "tighten idx run table" step.
pub fn tightFromLoose(arena: Allocator, map: *IdxRunMapLoose, thread_count: usize) Allocator.Error!IdxRunMap {
    lanes.forEach(thread_count, map.slots.len, SortSlots{ .map = map }, SortSlots.run);
    const slots = try arena.alloc([]const BakeIdxRun, map.slots.len);
    const base = try arena.alloc(u64, map.slots.len + 1);
    var off: u64 = 0;
    for (map.slots, slots, 0..) |slot, *dst, i| {
        base[i] = off;
        dst.* = slot.items;
        off += map.slots_idx_counts[i];
    }
    base[map.slots.len] = off;
    return .{ .slots = slots, .slots_base_idxs = base };
}

/// `rdim_bake_idx_from_idx_run`: where the run starts in the index runs
/// section; zero for an empty run or one not in the map.
pub fn idxFromIdxRun(map: *const IdxRunMap, idxes: []const u32) u32 {
    if (idxes.len == 0 or map.slots.len == 0) return 0;
    const hash = hashFromIdxRun(idxes);
    const slot_idx: usize = @intCast(hash % map.slots.len);
    var off: u64 = 0;
    for (map.slots[slot_idx]) |r| {
        if (r.hash == hash and std.mem.eql(u32, r.idxes, idxes)) return @truncate(map.slots_base_idxs[slot_idx] + off);
        off += r.idxes.len;
    }
    return 0;
}

/// The bake's "bake idx runs" step: every run, slot by slot.
pub fn bakeIdxRuns(arena: Allocator, map: *const IdxRunMap) Allocator.Error![]u32 {
    const total = if (map.slots_base_idxs.len == 0) 0 else map.slots_base_idxs[map.slots_base_idxs.len - 1];
    const out = try arena.alloc(u32, @intCast(total));
    var off: usize = 0;
    for (map.slots) |slot| {
        for (slot) |r| {
            @memcpy(out[off..][0..r.idxes.len], r.idxes);
            off += r.idxes.len;
        }
    }
    return out;
}
