//! The name map stages of a bake: names to symbols, types, source files
//! and units gathered and sorted, the index runs (parameter lists and
//! name match lists) deduplicated, and both laid out as sections. Ported
//! from `rdim_bake` ("build name maps", "build index runs", "bake idx
//! runs", "bake name maps") of the RAD Debugger's
//! `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");
const model = @import("model.zig");
const chunk_list = @import("chunk_list.zig");
const strings = @import("strings.zig");
const names = @import("names.zig");
const idx_runs = @import("idx_runs.zig");
const bake_state = @import("bake_state.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;
const NameMapKind = format.NameMapKind;
const Subset = model.Subset;
const idxOf = chunk_list.idxOf;

fn kindIdx(k: NameMapKind) usize {
    return @backingInt(k);
}

/// The name map kinds, in order, without `null`.
const kinds = [_]NameMapKind{ .global_variables, .thread_variables, .constants, .procedures, .types, .link_name_procedures, .normal_source_paths, .units };

fn insertSymbols(s: *State, map: *names.NameMap, list: *const model.SymbolChunkList, link_names: bool) Allocator.Error!void {
    var it = list.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*sym| try names.nameMapInsert(s.scratch, map, if (link_names) sym.link_name else sym.name, idxOf(sym));
    }
}

/// "build name maps".
pub fn buildNameMaps(s: *State) Allocator.Error!void {
    const p = s.params;
    const flags = p.subset_flags;
    const need = &s.name_maps_need_build;
    need[kindIdx(.global_variables)] = flags & Subset.global_variable_name_map.flag() != 0;
    need[kindIdx(.thread_variables)] = flags & Subset.thread_variable_name_map.flag() != 0;
    need[kindIdx(.constants)] = flags & Subset.constant_name_map.flag() != 0;
    need[kindIdx(.procedures)] = flags & Subset.procedure_name_map.flag() != 0;
    need[kindIdx(.types)] = flags & Subset.type_name_map.flag() != 0;
    need[kindIdx(.link_name_procedures)] = flags & Subset.link_name_procedure_name_map.flag() != 0;
    need[kindIdx(.normal_source_paths)] = flags & Subset.normal_source_path_name_map.flag() != 0;
    need[kindIdx(.units)] = flags & Subset.units.flag() != 0;

    for (kinds) |k| {
        const total: u64 = switch (k) {
            .global_variables => s.all_global_variables.total_count,
            .thread_variables => s.all_thread_variables.total_count,
            .constants => s.all_constants.total_count,
            .procedures, .link_name_procedures => s.all_procedures.total_count,
            .types => p.types.total_count,
            .normal_source_paths => p.src_files.total_count,
            .units => p.units.total_count,
            else => 0,
        };
        s.name_map_slot_counts[kindIdx(k)] = total + total / 4;
    }

    for (kinds) |k| {
        if (!need[kindIdx(k)]) continue;
        var map = try names.nameMapMake(s.scratch, s.name_map_slot_counts[kindIdx(k)]);
        switch (k) {
            .global_variables => try insertSymbols(s, &map, &s.all_global_variables, false),
            .thread_variables => try insertSymbols(s, &map, &s.all_thread_variables, false),
            .constants => try insertSymbols(s, &map, &s.all_constants, false),
            .procedures => try insertSymbols(s, &map, &s.all_procedures, false),
            .link_name_procedures => try insertSymbols(s, &map, &s.all_procedures, true),
            .types => {
                var it = p.types.first;
                while (it) |n| : (it = n.next) {
                    for (n.items()) |*t| try names.nameMapInsert(s.scratch, &map, t.name, idxOf(t));
                }
            },
            .normal_source_paths => {
                var it = p.src_files.first;
                while (it) |n| : (it = n.next) {
                    for (n.items()) |*f| try names.nameMapInsert(s.scratch, &map, try strings.normalizedFromPath(s.scratch, f.path), idxOf(f));
                }
            },
            .units => {
                var it = p.units.first;
                while (it) |n| : (it = n.next) {
                    for (n.items()) |*u| try names.nameMapInsert(s.scratch, &map, u.unit_name, idxOf(u));
                }
            },
            else => {},
        }
        names.sortSlots(&map, s.thread_count);
        s.name_maps[kindIdx(k)] = map;
    }
}

/// The indices of a match list, as the reference's `IdxRunNode` list.
fn matchIdxes(arena: Allocator, list: []const names.BakeName) Allocator.Error![]u32 {
    const idxs = try arena.alloc(u32, list.len);
    for (idxs, list) |*d, n| d.* = @truncate(n.idx);
    return idxs;
}

/// "build index runs": function and method parameter lists, and every
/// name map match list of more than one index.
pub fn buildIdxRuns(s: *State) Allocator.Error!void {
    const p = s.params;
    const need = p.subset_flags & model.subset_flag_name_maps != 0 or p.subset_flags & Subset.types.flag() != 0;
    if (!need) return;
    const slots_count = 64 + ((s.all_procedures.total_count + s.all_global_variables.total_count +
        s.all_thread_variables.total_count + p.udts.total_count) * 3) / 4;
    var map = try idx_runs.idxRunMapLooseMake(s.scratch, slots_count);

    var it = p.types.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*t| {
            if (t.count == 0 or (t.kind != .function and t.kind != .method)) continue;
            try idx_runs.idxRunMapLooseInsert(s.scratch, &map, try paramIdxRun(s.scratch, t));
        }
    }
    for (kinds) |k| {
        if (!s.name_maps_need_build[kindIdx(k)]) continue;
        const map_k = s.name_maps[kindIdx(k)] orelse continue;
        for (map_k.slots) |slot| {
            var matches: names.MatchIterator = .{ .items = slot.items };
            while (matches.next()) |m| {
                if (m.names.len > 1) try idx_runs.idxRunMapLooseInsert(s.scratch, &map, try matchIdxes(s.scratch, m.names));
            }
        }
    }
    s.idx_runs = try idx_runs.tightFromLoose(s.scratch, &map, s.thread_count);
}

/// A function or method type's parameter type indices; bake checks
/// beforehand that it has `count` of them.
pub fn paramIdxRun(arena: Allocator, t: *const model.Type) Allocator.Error![]u32 {
    const run = try arena.alloc(u32, t.count);
    for (run, t.param_types[0..t.count]) |*d, param| d.* = @truncate(idxOf(param));
    return run;
}

/// "bake idx runs".
pub fn bakeIdxRuns(s: *State) Allocator.Error!void {
    s.put(.index_runs, try idx_runs.bakeIdxRuns(s.arena, &s.idx_runs));
}

/// "bake name maps": each map's buckets and nodes; a name with one match
/// holds it, a name with more the start of its index run.
pub fn bakeNameMaps(s: *State) Allocator.Error!void {
    if (s.params.subset_flags & model.subset_flag_name_maps == 0) return;
    const maps = try bake_state.allocZeroed(s.arena, format.NameMap, NameMapKind.count);
    var node_counts: [NameMapKind.count]u64 = @splat(0);
    var bucket_total: u64 = 0;
    var node_total: u64 = 0;
    for (kinds) |k| {
        if (s.name_maps[kindIdx(k)]) |map| {
            for (map.slots) |slot| {
                var matches: names.MatchIterator = .{ .items = slot.items };
                while (matches.next()) |_| node_counts[kindIdx(k)] += 1;
            }
        }
        const m = &maps[kindIdx(k)];
        m.bucket_base_idx = @truncate(bucket_total);
        m.node_base_idx = @truncate(node_total);
        m.bucket_count = @truncate(s.name_map_slot_counts[kindIdx(k)]);
        m.node_count = @truncate(node_counts[kindIdx(k)]);
        bucket_total += m.bucket_count;
        node_total += m.node_count;
    }
    const buckets = try bake_state.allocZeroed(s.arena, format.NameMapBucket, bucket_total);
    const nodes = try bake_state.allocZeroed(s.arena, format.NameMapNode, node_total);
    for (kinds) |k| {
        const map = s.name_maps[kindIdx(k)] orelse continue;
        const m = maps[kindIdx(k)];
        const dst_buckets = buckets[m.bucket_base_idx..][0..m.bucket_count];
        const dst_nodes = nodes[m.node_base_idx..][0..m.node_count];
        var write: u32 = 0;
        const slot_count = @min(map.slots.len, dst_buckets.len);
        for (map.slots[0..slot_count], dst_buckets[0..slot_count]) |slot, *bucket| {
            if (slot.items.len == 0) continue;
            bucket.first_node = write;
            var matches: names.MatchIterator = .{ .items = slot.items };
            while (matches.next()) |match| {
                const node = &dst_nodes[write];
                node.string_idx = s.stringIdx(match.string);
                node.match_count = @truncate(match.names.len);
                if (match.names.len == 1) {
                    node.match_idx_or_idx_run_first = @truncate(match.names[0].idx);
                } else {
                    node.match_idx_or_idx_run_first = idx_runs.idxFromIdxRun(&s.idx_runs, try matchIdxes(s.scratch, match.names));
                }
                bucket.node_count += 1;
                write += 1;
            }
        }
    }
    s.put(.name_maps, maps);
    s.put(.name_map_buckets, buckets);
    s.put(.name_map_nodes, nodes);
}
