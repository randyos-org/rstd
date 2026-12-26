//! The first stages of a bake: every unit's symbols joined into tables,
//! and the address maps of scopes, global variables and units. Ported
//! from `rdim_bake` ("form joined symbol lists", "bake vmaps") of the RAD
//! Debugger's `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic Games
//! Tools).

const std = @import("std");
const format = @import("../format.zig");
const chunk_list = @import("chunk_list.zig");
const bake_state = @import("bake_state.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;
const idxOf = chunk_list.idxOf;

/// "form joined symbol lists, from all units": moves each unit's symbols,
/// scopes and inline sites into the joined lists, noting where each
/// unit's begin.
pub fn joinSymbols(s: *State) Allocator.Error!void {
    s.unit_symbol_ranges = try s.scratch.alloc(bake_state.UnitSymbolRanges, @intCast(s.params.units.total_count));
    var unit_idx: usize = 0;
    var it = s.params.units.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*unit| {
            if (unit_idx >= s.unit_symbol_ranges.len) return;
            s.unit_symbol_ranges[unit_idx] = .{
                .procedures_first_idx = s.all_procedures.total_count + 1,
                .procedures_count = unit.procedures.total_count,
                .global_variables_first_idx = s.all_global_variables.total_count + 1,
                .global_variables_count = unit.global_variables.total_count,
                .thread_variables_first_idx = s.all_thread_variables.total_count + 1,
                .thread_variables_count = unit.thread_variables.total_count,
                .constants_first_idx = s.all_constants.total_count + 1,
                .constants_count = unit.constants.total_count,
            };
            s.all_global_variables.concatInPlace(&unit.global_variables);
            s.all_thread_variables.concatInPlace(&unit.thread_variables);
            s.all_constants.concatInPlace(&unit.constants);
            s.all_procedures.concatInPlace(&unit.procedures);
            s.all_scopes.concatInPlace(&unit.scopes);
            s.all_inline_sites.concatInPlace(&unit.inline_sites);
            unit_idx += 1;
        }
    }
}

/// `VMapRecord`: a range starting at `voff`, of `-negative_size` bytes.
const VMapRecord = struct {
    negative_size: u32,
    voff: u64,
    idx: u32,

    /// The reference's twelve-byte radix sort leaves records in this
    /// order: by `voff`, then `negative_size`, stably.
    fn lessThan(_: void, a: VMapRecord, b: VMapRecord) bool {
        if (a.voff != b.voff) return a.voff < b.voff;
        return a.negative_size < b.negative_size;
    }
};

fn negativeSize(size: u64) u32 {
    return 0 -% @as(u32, @truncate(size));
}

/// "bake vmaps": the scope, global variable and unit address maps.
pub fn bakeVmaps(s: *State) Allocator.Error!void {
    var records: std.ArrayList(VMapRecord) = .empty;

    // Scopes.
    if (!s.params.skip_scope_vmap) {
        var it = s.all_scopes.first;
        while (it) |n| : (it = n.next) {
            for (n.items()) |*scope| {
                const scope_idx: u32 = @truncate(idxOf(scope));
                var r = scope.voff_ranges.first;
                while (r) |rn| : (r = rn.next) {
                    try records.append(s.scratch, .{ .voff = rn.v.min, .negative_size = negativeSize(rn.v.max -% rn.v.min), .idx = scope_idx });
                }
            }
        }
    }
    try bakeVmap(s, .scope_vmap, records.items);

    // Global variables at a fixed module offset.
    records.clearRetainingCapacity();
    {
        var it = s.all_global_variables.first;
        while (it) |n| : (it = n.next) {
            for (n.items()) |*sym| {
                const first_case = sym.location_cases.first orelse continue;
                if (sym.location_cases.count != 1 or first_case.location.kind != .module_off) continue;
                const size: u64 = if (sym.type) |t| t.byte_size else 1;
                try records.append(s.scratch, .{
                    .voff = first_case.location.offset,
                    .negative_size = negativeSize(size),
                    .idx = @truncate(idxOf(sym)),
                });
            }
        }
    }
    try bakeVmap(s, .global_vmap, records.items);

    // Units.
    records.clearRetainingCapacity();
    {
        var it = s.params.units.first;
        while (it) |n| : (it = n.next) {
            for (n.items()) |*unit| {
                const unit_idx: u32 = @truncate(idxOf(unit));
                var c = unit.voff_ranges.chunks.first;
                while (c) |cn| : (c = cn.next) {
                    for (cn.items()) |r| {
                        try records.append(s.scratch, .{ .voff = r.min, .negative_size = negativeSize(r.max -% r.min), .idx = unit_idx });
                    }
                }
            }
        }
    }
    try bakeVmap(s, .unit_vmap, records.items);
}

const RangeNode = struct {
    voff_min: u64,
    voff_max: u64,
    idx: u64,
};

/// Sorts the records and flattens their nesting into a map: each entry
/// starts where the innermost range covering it changes.
fn bakeVmap(s: *State, kind: format.SectionKind, records: []VMapRecord) Allocator.Error!void {
    if (records.len == 0) return;
    std.mem.sort(VMapRecord, records, {}, VMapRecord.lessThan);

    const vmap = try bake_state.allocZeroed(s.arena, format.VMapEntry, records.len * 2 + 1);
    var stack: std.ArrayList(RangeNode) = .empty;
    var ptr: usize = 0;
    var last_recorded_voff: u64 = 0;
    var record_idx: usize = 0;
    while (record_idx <= records.len) : (record_idx += 1) {
        var min: u64 = std.math.maxInt(u64);
        var max: u64 = std.math.maxInt(u64);
        var idx: u64 = 0;
        if (record_idx < records.len) {
            const record = records[record_idx];
            min = record.voff;
            max = record.voff +% (0 -% record.negative_size);
            idx = record.idx;
        }

        // Pop the ranges ended by now.
        while (stack.items.len > 0) {
            const top = stack.items[stack.items.len - 1];
            if (top.voff_max > min) break;
            stack.items.len -= 1;
            if (top.voff_max != last_recorded_voff) ptr += 1;
            vmap[ptr].voff = top.voff_max;
            vmap[ptr].idx = if (stack.items.len > 0) stack.items[stack.items.len - 1].idx else 0;
            last_recorded_voff = vmap[ptr].voff;
        }

        // Push this one.
        if (record_idx < records.len) {
            try stack.append(s.scratch, .{ .voff_min = min, .voff_max = max, .idx = idx });
            if (min != last_recorded_voff) ptr += 1;
            vmap[ptr].voff = min;
            vmap[ptr].idx = idx;
            last_recorded_voff = min;
        }
    }
    if (last_recorded_voff != 0) ptr += 1;
    s.put(kind, vmap[0..ptr]);
}
