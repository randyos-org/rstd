//! The string stages of a bake: every string the file names gathered into
//! the deduplicated string map, then laid out as the string table and its
//! data. Ported from `rdim_bake` ("build string map", "bake strings") of
//! the RAD Debugger's `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic
//! Games Tools).

const std = @import("std");
const model = @import("model.zig");
const strings = @import("strings.zig");
const bake_state = @import("bake_state.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;

fn insertSymbolNames(s: *State, map: *strings.StringMapLoose, list: *const model.SymbolChunkList) Allocator.Error!void {
    var it = list.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*sym| {
            try strings.stringMapLooseInsert(s.scratch, map, sym.name);
            try strings.stringMapLooseInsert(s.scratch, map, sym.link_name);
        }
    }
}

/// "build string map": needs the joined symbols and the path tree.
pub fn buildStringMap(s: *State) Allocator.Error!void {
    const p = s.params;
    const slots_count = 64 + s.all_procedures.total_count + s.all_global_variables.total_count +
        s.all_thread_variables.total_count + p.types.total_count / 2;
    var map = try strings.stringMapLooseMake(s.scratch, slots_count);
    const a = s.scratch;

    try strings.stringMapLooseInsert(a, &map, p.top_level_info.exe_name);
    try strings.stringMapLooseInsert(a, &map, p.top_level_info.producer_name);
    var sec = p.binary_sections.first;
    while (sec) |n| : (sec = n.next) try strings.stringMapLooseInsert(a, &map, n.v.name);
    var path = s.path_tree.first;
    while (path) |n| : (path = n.next_order) try strings.stringMapLooseInsert(a, &map, n.name);

    var file_it = p.src_files.first;
    while (file_it) |n| : (file_it = n.next) {
        for (n.items()) |*f| try strings.stringMapLooseInsert(a, &map, try strings.normalizedFromPath(a, f.path));
    }
    var unit_it = p.units.first;
    while (unit_it) |n| : (unit_it = n.next) {
        for (n.items()) |*u| {
            for ([_][]const u8{ u.unit_name, u.compiler_name, u.source_file, u.object_file, u.archive_file, u.build_path }) |str| {
                try strings.stringMapLooseInsert(a, &map, str);
            }
        }
    }
    var ns_it = p.namespaces.first;
    while (ns_it) |n| : (ns_it = n.next) {
        for (n.items()) |*ns| try strings.stringMapLooseInsert(a, &map, ns.name);
    }
    var type_it = p.types.first;
    while (type_it) |n| : (type_it = n.next) {
        for (n.items()) |*t| try strings.stringMapLooseInsert(a, &map, t.name);
    }
    var udt_it = p.udts.first;
    while (udt_it) |n| : (udt_it = n.next) {
        for (n.items()) |*udt| {
            var m = udt.first_member;
            while (m) |mem| : (m = mem.next) try strings.stringMapLooseInsert(a, &map, mem.name);
            var e = udt.first_enum_val;
            while (e) |val| : (e = val.next) try strings.stringMapLooseInsert(a, &map, val.name);
        }
    }
    try insertSymbolNames(s, &map, &s.all_global_variables);
    try insertSymbolNames(s, &map, &s.all_thread_variables);
    try insertSymbolNames(s, &map, &s.all_procedures);
    try insertSymbolNames(s, &map, &s.all_constants);
    var site_it = s.all_inline_sites.first;
    while (site_it) |n| : (site_it = n.next) {
        for (n.items()) |*site| try strings.stringMapLooseInsert(a, &map, site.name);
    }
    var scope_it = s.all_scopes.first;
    while (scope_it) |n| : (scope_it = n.next) {
        for (n.items()) |*scope| {
            var local_it = scope.locals.first;
            while (local_it) |ln| : (local_it = ln.next) {
                for (ln.items()) |*local| try strings.stringMapLooseInsert(a, &map, local.name);
            }
        }
    }

    s.strings = try strings.tightFromLoose(s.scratch, &map, s.thread_count);
}

/// "bake strings": the string table (each string's offset; entry 0 for the
/// empty string) and the strings' bytes, in map order.
pub fn bakeStrings(s: *State) Allocator.Error!void {
    const offs = try bake_state.allocZeroed(s.arena, u32, s.strings.total_count + 1);
    var size: u64 = 0;
    for (s.strings.slots, 0..) |slot, slot_idx| {
        for (slot, 0..) |str, i| {
            offs[@intCast(s.strings.slots_base_idxs[slot_idx] + i + 1)] = @truncate(size);
            size += str.string.len;
        }
    }
    const data = try s.arena.alloc(u8, @intCast(size));
    var off: usize = 0;
    for (s.strings.slots) |slot| {
        for (slot) |str| {
            @memcpy(data[off..][0..str.string.len], str.string);
            off += str.string.len;
        }
    }
    s.put(.string_data, data);
    s.put(.string_table, offs);
}
