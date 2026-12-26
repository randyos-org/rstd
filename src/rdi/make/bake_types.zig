//! The type and unit stages of a bake: namespaces, user-defined types with
//! their members, type nodes, units, inline sites, the top-level info and
//! the binary sections. Ported from `rdim_bake` ("bake namespaces", "bake
//! UDTs", "bake units, types, inline sites", "do small final baking
//! tasks") of the RAD Debugger's `rdi_make/rdi_make_local.c` at d33d0a49
//! (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");
const types = @import("../types.zig");
const model = @import("model.zig");
const chunk_list = @import("chunk_list.zig");
const idx_runs = @import("idx_runs.zig");
const lanes = @import("lanes.zig");
const bake_state = @import("bake_state.zig");
const bake_names = @import("bake_names.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;
const ContainerKind = format.ContainerKind;
const idxOf = chunk_list.idxOf;
const u32Of = bake_state.u32Of;

/// "bake namespaces".
pub fn bakeNamespaces(s: *State) Allocator.Error!void {
    const out = try bake_state.allocZeroed(s.arena, format.Namespace, s.params.namespaces.total_count + 1);
    var it = s.params.namespaces.first;
    while (it) |n| : (it = n.next) {
        for (n.items(), 0..) |*src, i| {
            const at = n.base_idx + i + 1;
            if (at >= out.len) continue;
            const dst = &out[@intCast(at)];
            dst.name_string_idx = s.stringIdx(src.name);
            if (src.parent_namespace) |parent| {
                dst.container_flags |= ContainerKind.namespace;
                dst.container_idx = u32Of(idxOf(parent));
            } else if (src.parent_scope) |parent| {
                dst.container_flags |= ContainerKind.scope;
                dst.container_idx = u32Of(idxOf(parent));
            } else if (src.parent_type) |parent| {
                if (parent.udt) |udt| {
                    dst.container_flags |= ContainerKind.type_kind;
                    dst.container_idx = u32Of(idxOf(udt));
                }
            }
        }
    }
    s.put(.namespaces, out);
}

fn listLength(first: anytype) u64 {
    var n: u64 = 0;
    var it = first;
    while (it) |node| : (it = node.next) n += 1;
    return n;
}

/// "bake UDTs": members and enum values laid out UDT by UDT, from 1.
pub fn bakeUdts(s: *State) Allocator.Error!void {
    var member_total: u64 = 0;
    var enum_total: u64 = 0;
    var it = s.params.udts.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*udt| {
            member_total += listLength(udt.first_member);
            enum_total += listLength(udt.first_enum_val);
        }
    }
    const udts = try bake_state.allocZeroed(s.arena, types.Udt, s.params.udts.total_count + 1);
    const members = try bake_state.allocZeroed(s.arena, types.Member, member_total + 1);
    const enum_members = try bake_state.allocZeroed(s.arena, types.EnumMember, enum_total + 1);
    var member_off: u64 = 1;
    var enum_off: u64 = 1;
    it = s.params.udts.first;
    while (it) |n| : (it = n.next) {
        for (n.items(), 0..) |*src, i| {
            const at = n.base_idx + i + 1;
            if (at >= udts.len) continue;
            const dst = &udts[@intCast(at)];
            dst.self_type_idx = u32Of(idxOf(src.self_type));
            dst.file_idx = u32Of(idxOf(src.src_file));
            dst.line = src.line;
            dst.col = src.col;
            if (src.container_scope) |c| {
                dst.container_flags |= ContainerKind.scope & format.ContainerFlags.kind_mask;
                dst.container_idx = u32Of(idxOf(c));
            } else if (src.container_namespace) |c| {
                dst.container_flags |= ContainerKind.namespace & format.ContainerFlags.kind_mask;
                dst.container_idx = u32Of(idxOf(c));
            } else if (src.container_type) |c| {
                dst.container_flags |= ContainerKind.type_kind & format.ContainerFlags.kind_mask;
                dst.container_idx = u32Of(idxOf(c.udt));
            }
            if (src.first_member != null) {
                const first = member_off;
                var m = src.first_member;
                while (m) |mem| : (m = mem.next) {
                    const d = &members[@intCast(member_off)];
                    d.kind = mem.kind;
                    d.name_string_idx = s.stringIdx(mem.name);
                    d.type_idx = u32Of(idxOf(mem.type));
                    d.off = mem.off;
                    member_off += 1;
                }
                dst.member_first = u32Of(first);
                dst.member_count = u32Of(member_off - first);
            } else if (src.first_enum_val != null) {
                const first = enum_off;
                var e = src.first_enum_val;
                while (e) |val| : (e = val.next) {
                    const d = &enum_members[@intCast(enum_off)];
                    d.name_string_idx = s.stringIdx(val.name);
                    d.val = val.val;
                    enum_off += 1;
                }
                dst.flags |= types.UdtFlags.enum_members;
                dst.member_first = u32Of(first);
                dst.member_count = u32Of(enum_off - first);
            }
        }
    }
    s.put(.udts, udts);
    s.put(.members, members);
    s.put(.enum_members, enum_members);
}

const TypeCtx = struct {
    s: *State,
    chunks: []const *model.TypeChunkList.Node,
    out: []types.TypeNode,
    /// Each function or method type's parameter run, laid out before.
    param_runs: []const []const u32,

    fn run(c: TypeCtx, chunk_idx: usize) void {
        const n = c.chunks[chunk_idx];
        for (n.items(), 0..) |*src, i| {
            const at: usize = @intCast(n.base_idx + i);
            if (at + 1 >= c.out.len) continue;
            const dst = &c.out[at + 1];
            dst.kind = src.kind;
            dst.flags = @truncate(src.flags);
            dst.byte_size = src.byte_size;
            const k = src.kind;
            if (k.isBuiltIn()) {
                dst.payload[0] = c.s.stringIdx(src.name);
            } else if (k == .array) {
                var direct_size: u64 = 1;
                if (src.direct_type) |d| {
                    if (d.byte_size > 0) direct_size = d.byte_size;
                }
                dst.payload = types.TypeNode.constructed(u32Of(idxOf(src.direct_type)), u32Of(src.byte_size / direct_size), 0);
            } else if (k.isConstructed()) {
                const run_or_owner = switch (k) {
                    .function, .method => idx_runs.idxFromIdxRun(&c.s.idx_runs, c.param_runs[at]),
                    .member_ptr => u32Of(idxOf(src.owner_type)),
                    else => 0,
                };
                dst.payload = types.TypeNode.constructed(u32Of(idxOf(src.direct_type)), src.count, run_or_owner);
            } else if (k.isUserDefined()) {
                dst.payload = types.TypeNode.userDefined(c.s.stringIdx(src.name), u32Of(idxOf(src.direct_type)), u32Of(idxOf(src.udt)));
            } else if (k == .bitfield) {
                dst.payload = types.TypeNode.bitfield(u32Of(idxOf(src.direct_type)), src.off, src.count);
            }
        }
    }
};

/// "bake type nodes", one type chunk per piece of work.
pub fn bakeTypeNodes(s: *State) Allocator.Error!void {
    const total = s.params.types.total_count;
    const out = try bake_state.allocZeroed(s.arena, types.TypeNode, total + 1);
    const param_runs = try s.scratch.alloc([]const u32, @intCast(total));
    @memset(param_runs, &.{});
    var chunks: std.ArrayList(*model.TypeChunkList.Node) = .empty;
    var it = s.params.types.first;
    while (it) |n| : (it = n.next) {
        try chunks.append(s.scratch, n);
        for (n.items(), 0..) |*t, i| {
            const at = n.base_idx + i;
            if (at >= param_runs.len) continue;
            if (t.kind == .function or t.kind == .method) param_runs[@intCast(at)] = try bake_names.paramIdxRun(s.scratch, t);
        }
    }
    lanes.forEach(s.thread_count, chunks.items.len, TypeCtx{ .s = s, .chunks = chunks.items, .out = out, .param_runs = param_runs }, TypeCtx.run);
    s.put(.type_nodes, out);
}

/// "bake units".
pub fn bakeUnits(s: *State) Allocator.Error!void {
    const out = try bake_state.allocZeroed(s.arena, format.Unit, s.params.units.total_count + 1);
    var unit_idx: usize = 0;
    var it = s.params.units.first;
    while (it) |n| : (it = n.next) {
        for (n.items(), 0..) |*src, i| {
            const at = n.base_idx + i + 1;
            if (at >= out.len or unit_idx >= s.unit_symbol_ranges.len) continue;
            const r = s.unit_symbol_ranges[unit_idx];
            unit_idx += 1;
            const dst = &out[@intCast(at)];
            dst.unit_name_string_idx = s.stringIdx(src.unit_name);
            dst.compiler_name_string_idx = s.stringIdx(src.compiler_name);
            dst.source_file_path_node = s.pathIdx(src.source_file);
            dst.object_file_path_node = s.pathIdx(src.object_file);
            dst.archive_file_path_node = s.pathIdx(src.archive_file);
            dst.build_path_node = s.pathIdx(src.build_path);
            dst.language = src.language;
            dst.line_table_idx = u32Of(idxOf(src.line_table));
            dst.procedures_first_idx = u32Of(r.procedures_first_idx);
            dst.procedures_count = u32Of(r.procedures_count);
            dst.global_variables_first_idx = u32Of(r.global_variables_first_idx);
            dst.global_variables_count = u32Of(r.global_variables_count);
            dst.thread_variables_first_idx = u32Of(r.thread_variables_first_idx);
            dst.thread_variables_count = u32Of(r.thread_variables_count);
            dst.constants_first_idx = u32Of(r.constants_first_idx);
            dst.constants_count = u32Of(r.constants_count);
        }
    }
    s.put(.units, out);
}

/// "bake inline sites".
pub fn bakeInlineSites(s: *State) Allocator.Error!void {
    const out = try bake_state.allocZeroed(s.arena, format.InlineSite, s.all_inline_sites.total_count + 1);
    var it = s.all_inline_sites.first;
    while (it) |n| : (it = n.next) {
        for (n.items(), 0..) |*src, i| {
            const at = n.base_idx + i + 1;
            if (at >= out.len) continue;
            const dst = &out[@intCast(at)];
            dst.name_string_idx = s.stringIdx(src.name);
            dst.type_idx = u32Of(idxOf(src.type));
            dst.owner_type_idx = u32Of(idxOf(src.owner));
            dst.line_table_idx = u32Of(idxOf(src.line_table));
        }
    }
    s.put(.inline_sites, out);
}

/// "bake top level info" and "bake binary sections".
pub fn bakeTopLevel(s: *State) Allocator.Error!void {
    const tli = s.params.top_level_info;
    const top = try bake_state.allocZeroed(s.arena, format.TopLevelInfo, 1);
    top[0].arch = tli.arch;
    top[0].exe_name_string_idx = s.stringIdx(tli.exe_name);
    top[0].exe_hash = tli.exe_hash;
    top[0].voff_max = tli.voff_max;
    top[0].guid = tli.guid;
    top[0].producer_name_string_idx = s.stringIdx(tli.producer_name);
    s.put(.top_level_info, top);

    const sections = try bake_state.allocZeroed(s.arena, format.BinarySection, s.params.binary_sections.count + 1);
    var dst_idx: usize = 1;
    var it = s.params.binary_sections.first;
    while (it) |n| : (it = n.next) {
        if (dst_idx >= sections.len) break;
        const dst = &sections[dst_idx];
        dst.name_string_idx = s.stringIdx(n.v.name);
        dst.flags = n.v.flags;
        dst.voff_first = n.v.voff_first;
        dst.voff_opl = n.v.voff_opl;
        dst.foff_first = n.v.foff_first;
        dst.foff_opl = n.v.foff_opl;
        dst_idx += 1;
    }
    s.put(.binary_sections, sections[0..dst_idx]);
}
