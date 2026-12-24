//! The scope and symbol stages of a bake: scopes with their address
//! ranges and locals, then every symbol table with its locations (set
//! elements, bytecode, constant data). Ported from `rdim_bake` ("bake
//! scopes, gather locals", "bake symbols") of the RAD Debugger's
//! `rdi_make/rdi_make_local.c` at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const format = @import("../format.zig");
const location = @import("../location.zig");
const model = @import("model.zig");
const chunk_list = @import("chunk_list.zig");
const bytecode = @import("bytecode.zig");
const lanes = @import("lanes.zig");
const bake_state = @import("bake_state.zig");
const bake_call_sites = @import("bake_call_sites.zig");

const Allocator = std.mem.Allocator;
const State = bake_state.State;
const idxOf = chunk_list.idxOf;
const u32Of = bake_state.u32Of;

/// "bake scopes, gather locals": each scope's ranges and locals laid out
/// in scope order; the locals are copied, in that order, into
/// `all_locals`, the local variables table.
pub fn bakeScopes(s: *State) Allocator.Error!void {
    var voff_total: u64 = 0;
    var local_total: u64 = 0;
    var it = s.all_scopes.first;
    while (it) |n| : (it = n.next) {
        for (n.items()) |*scope| {
            voff_total += 2 * scope.voff_ranges.count;
            local_total += scope.locals.total_count;
        }
    }
    const scopes = try bake_state.allocZeroed(s.arena, format.Scope, s.all_scopes.total_count + 1);
    const voffs = try bake_state.allocZeroed(s.arena, u64, voff_total + 1);
    const locals_node = try s.scratch.create(model.SymbolChunkList.Node);
    locals_node.* = .{ .v = try s.scratch.alloc(model.Symbol, @intCast(local_total)), .count = local_total };

    var voff_off: u64 = 1;
    var local_off: u64 = 1;
    it = s.all_scopes.first;
    while (it) |n| : (it = n.next) {
        for (n.items(), 0..) |*src, i| {
            const at = n.base_idx + i + 1;
            if (at >= scopes.len) continue;
            const voff_first = voff_off;
            var r = src.voff_ranges.first;
            while (r) |rn| : (r = rn.next) {
                if (voff_off + 1 >= voffs.len) break;
                voffs[@intCast(voff_off)] = rn.v.min;
                voffs[@intCast(voff_off + 1)] = rn.v.max;
                voff_off += 2;
            }
            const local_first = local_off;
            var l = src.locals.first;
            while (l) |ln| : (l = ln.next) {
                for (ln.items()) |*local| {
                    if (local_off > local_total) break;
                    locals_node.v[@intCast(local_off - 1)] = .{
                        .chunk = locals_node,
                        .is_extern = local.is_extern,
                        .is_param = local.is_param,
                        .name = local.name,
                        .link_name = local.link_name,
                        .type = local.type,
                        .container_scope = src,
                        .root_scope = local.root_scope,
                        .location_cases = local.location_cases,
                    };
                    local_off += 1;
                }
            }
            const dst = &scopes[@intCast(at)];
            dst.proc_idx = u32Of(idxOf(src.symbol));
            dst.parent_scope_idx = u32Of(idxOf(src.parent_scope));
            dst.first_child_scope_idx = u32Of(idxOf(src.first_child));
            dst.next_sibling_scope_idx = u32Of(idxOf(src.next_sibling));
            dst.voff_range_first = u32Of(voff_first);
            dst.voff_range_opl = u32Of(voff_off);
            dst.local_first = u32Of(local_first);
            dst.local_count = u32Of(local_off - local_first);
            dst.inline_site_idx = u32Of(idxOf(src.inline_site));
        }
    }
    s.all_locals = .{ .first = locals_node, .last = locals_node, .chunk_count = 1, .total_count = local_total };
    s.put(.scopes, scopes);
    s.put(.scope_voff_data, voffs);
}

/// Where one chunk of symbols puts its location data.
const ChunkLayout = struct {
    node: *model.SymbolChunkList.Node,
    out: []format.Symbol,
    bytecode_off: u64,
    constant_off: u64,
    set_element_off: u64,
};

const SymbolCtx = struct {
    s: *State,
    chunks: []const ChunkLayout,
    bytecode_data: []u8,
    constant_data: []u8,
    set_elements: []format.LocationSetElement,

    fn run(c: SymbolCtx, chunk_idx: usize) void {
        const l = c.chunks[chunk_idx];
        var bytecode_off: usize = @intCast(l.bytecode_off);
        var constant_off: usize = @intCast(l.constant_off);
        var set_idx: u64 = l.set_element_off;
        for (l.node.items(), 0..) |*src, i| {
            const at: usize = @intCast(l.node.base_idx + i + 1);
            if (at >= l.out.len) continue;
            const dst = &l.out[at];
            dst.name_string_idx = c.s.stringIdx(src.name);
            dst.type_idx = u32Of(idxOf(src.type));
            dst.root_scope_idx = u32Of(idxOf(src.root_scope));
            dst.link_name_string_idx = c.s.stringIdx(src.link_name);
            if (src.is_param) dst.symbol_flags |= format.SymbolFlags.is_param;
            if (src.is_thunk) dst.symbol_flags |= format.SymbolFlags.is_thunk;
            if (src.is_extern) dst.container_flags |= format.ContainerFlags.external;
            if (src.container_scope) |scope| {
                dst.container_flags |= format.ContainerKind.scope;
                dst.container_idx = u32Of(idxOf(scope));
            } else if (src.container_type) |t| {
                dst.container_flags |= format.ContainerKind.type_kind;
                dst.container_idx = u32Of(idxOf(t.udt));
            } else if (src.container_namespace) |ns| {
                dst.container_flags |= format.ContainerKind.namespace;
                dst.container_idx = u32Of(idxOf(ns));
            }

            // A symbol of several cases is a set; each element holds one.
            const case_count = setCount(&src.location_cases);
            var elements: []format.LocationSetElement = &.{};
            if (case_count != 0) {
                const first: usize = @intCast(@min(set_idx, c.set_elements.len));
                const n: usize = @intCast(@min(case_count, c.set_elements.len - first));
                elements = c.set_elements[first..][0..n];
                dst.location |= location.fromSet(@truncate(set_idx), @truncate(case_count));
                set_idx += case_count;
            }
            var case_it = src.location_cases.first;
            var case_idx: usize = 0;
            while (case_it) |cs| : (case_it = cs.next) {
                const loc = &cs.location;
                var bits: u64 = (@as(u64, @backingInt(loc.kind)) << location.kind_shift) & location.kind_mask;
                switch (loc.kind) {
                    .addr_reg_plus_off, .addr_addr_reg_plus_off => {
                        bits |= (@as(u64, loc.reg_code) << location.reg_code_shift) & location.reg_code_mask;
                        bits |= (loc.offset << location.reg_off_shift) & location.reg_off_mask;
                    },
                    .val_reg => bits |= (@as(u64, loc.reg_code) << location.reg_code_shift) & location.reg_code_mask,
                    .addr_bytecode_stream, .val_bytecode_stream => {
                        bits |= (@as(u64, bytecode_off) << location.off_shift) & location.off_mask;
                        if (bytecode_off < c.bytecode_data.len) {
                            bytecode_off += bytecode.encode(loc.bytecode, c.bytecode_data[bytecode_off..]);
                        }
                        // The stop op, which the zeroed buffer holds.
                        bytecode_off += 1;
                    },
                    .module_off, .tls_off => bits |= (loc.offset << location.off_shift) & location.off_mask,
                    .constant_data_off => {
                        bits |= (@as(u64, constant_off) << location.off_shift) & location.off_mask;
                        const room = c.constant_data.len -| constant_off;
                        const n = @min(room, loc.value_data.len);
                        @memcpy(c.constant_data[constant_off..][0..n], loc.value_data[0..n]);
                        constant_off += loc.value_data.len;
                    },
                    else => {},
                }
                if (elements.len == 0) {
                    dst.location |= bits;
                } else if (case_idx < elements.len) {
                    elements[case_idx].voff_first = cs.voff_range.min;
                    elements[case_idx].voff_opl = cs.voff_range.max;
                    elements[case_idx].location |= bits;
                }
                case_idx += 1;
            }
        }
    }
};

/// How many elements the set of `cases` has, 0 where it is none: one case
/// that holds everywhere. One for a range of code is a set, too, where the
/// reference drops its range and the location holds everywhere.
fn setCount(cases: *const model.LocationCaseList) u64 {
    const first = cases.first orelse return 0;
    return if (cases.count > 1 or first.voff_range.min != 0) cases.count else 0;
}

/// "bake symbols": the global variable, thread variable, procedure,
/// constant and local variable tables. Location data is laid out chunk by
/// chunk, as the reference does on one lane: each case reserves its
/// bytecode and a stop byte, whatever its kind. The call sites' values,
/// which are in no table of the format, come last.
pub fn bakeSymbols(s: *State) Allocator.Error!void {
    const lists = [_]struct { *model.SymbolChunkList, ?format.SectionKind }{
        .{ &s.all_global_variables, .global_variables },
        .{ &s.all_thread_variables, .thread_variables },
        .{ &s.all_procedures, .procedures },
        .{ &s.all_constants, .constants },
        .{ &s.all_locals, .local_variables },
        .{ &s.call_site_values, null },
    };
    var chunks: std.ArrayList(ChunkLayout) = .empty;
    var bytecode_total: u64 = 0;
    var constant_total: u64 = 0;
    var set_total: u64 = 0;
    var last: []const format.Symbol = &.{};
    for (lists) |entry| {
        const list, const kind = entry;
        const out = try bake_state.allocZeroed(s.arena, format.Symbol, list.total_count + 1);
        if (kind) |k| s.put(k, out) else last = out;
        var it = list.first;
        while (it) |n| : (it = n.next) {
            try chunks.append(s.scratch, .{ .node = n, .out = out, .bytecode_off = bytecode_total, .constant_off = constant_total, .set_element_off = set_total });
            for (n.items()) |*sym| {
                set_total += setCount(&sym.location_cases);
                var c = sym.location_cases.first;
                while (c) |cs| : (c = cs.next) {
                    constant_total += cs.location.value_data.len;
                    bytecode_total += @as(u64, cs.location.bytecode.encoded_size) + 1;
                }
            }
        }
    }
    const ctx: SymbolCtx = .{
        .s = s,
        .chunks = chunks.items,
        .bytecode_data = try bake_state.allocZeroed(s.arena, u8, bytecode_total),
        .constant_data = try bake_state.allocZeroed(s.arena, u8, constant_total),
        .set_elements = try bake_state.allocZeroed(s.arena, format.LocationSetElement, set_total),
    };
    lanes.forEach(s.thread_count, chunks.items.len, ctx, SymbolCtx.run);
    s.put(.locations_bytecode_data, ctx.bytecode_data);
    s.put(.locations_constant_data, ctx.constant_data);
    s.put(.locations_set_elements, ctx.set_elements);
    try bake_call_sites.bake(s, last);
}
