//! The subprograms that have code, each with the scopes of its blocks and
//! of what is inlined into it.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const model = @import("../make/model.zig");
const building = @import("../make/building.zig");
const call_sites = @import("call_sites.zig");
const context = @import("context.zig");
const expressions = @import("expressions.zig");
const functions = @import("functions.zig");
const names = @import("names.zig");
const type_table = @import("types/table.zig");
const units = @import("units.zig");
const variables = @import("variables.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Ref = dwarf.File.Ref;

/// Blocks in blocks are followed no further than this.
const max_depth = 512;

const chunk_cap = 1024;

/// Every unit's procedures, in the image's order. A function in another
/// one is a procedure of its own.
pub fn build(c: *Context) Allocator.Error!void {
    if (!c.hasAny(&.{ .procedures, .scopes, .locals, .procedure_name_map, .link_name_procedure_name_map })) return;
    for (c.f.units, 0..) |*u, ui| {
        for (u.dies, 0..) |*d, di| {
            if (d.tag() != TAG.subprogram) continue;
            const r: Ref = .{ .unit = @intCast(ui), .die = @intCast(di) };
            const ranges = try c.codeOf(r);
            if (ranges.len != 0) try procedure(c, r, ranges);
        }
    }
    placeLocalUdts(c);
}

/// The entry that first declares what `r` is an instance or a definition
/// of; `r` itself where it is neither.
fn declaration(f: *const dwarf.File, r: Ref) Ref {
    var at = r;
    for (0..8) |_| at = f.origin(at) orelse break;
    return at;
}

fn linkName(f: *const dwarf.File, r: Ref) []const u8 {
    const found = f.find(r, AT.linkage_name) orelse f.find(r, AT.MIPS_linkage_name) orelse return "";
    return f.string(found.ref.unit, found.value) orelse "";
}

fn procedure(c: *Context, r: Ref, ranges: []const dwarf.File.Range) Allocator.Error!void {
    const f = c.f;
    const dst = c.unit_states[r.unit].dst;
    const symbol = try dst.procedures.push(c.arena, chunk_cap);
    symbol.name = f.name(r);
    if (symbol.name.len == 0) symbol.name = functions.nameAt(c.functions, ranges[0].min);
    symbol.is_extern = if (f.find(r, AT.external)) |e| (e.value.toUnsigned() orelse 0) != 0 else false;
    symbol.is_thunk = f.find(r, AT.trampoline) != null;
    symbol.type = try type_table.fromRef(c, declaration(f, r));
    var link_name = linkName(f, r);
    // a C function's is its name
    if (link_name.len == 0 and symbol.is_extern) link_name = symbol.name;
    if (!c.p.single_symbol_name or symbol.name.len == 0) symbol.link_name = link_name;
    if (names.declaredIn(f, r)) |in| {
        const tag = f.tag(in);
        if (names.isNamespace(tag)) {
            symbol.container_namespace = try names.namespaceOf(c, in);
        } else if (names.isRecord(tag)) symbol.container_type = try type_table.fromRef(c, in);
    }

    const scope = try pushScope(c, dst, r, ranges);
    scope.symbol = symbol;
    symbol.root_scope = scope;
    const env: expressions.Env = .{ .c = c, .unit = r.unit, .frame = try variables.frameOf(c, r, symbol) };
    try children(env, dst, scope, r, 0);
}

fn pushScope(c: *Context, dst: *model.Unit, r: Ref, ranges: []const dwarf.File.Range) Allocator.Error!*model.Scope {
    const scope = try dst.scopes.push(c.arena, chunk_cap);
    for (ranges) |x| try building.scopePushVoffRange(c.arena, &dst.scopes, scope, .{ .min = x.min, .max = x.max });
    // the entry and those it is an instance of, which may be what declares
    // a type
    var at: ?Ref = r;
    for (0..8) |_| {
        const gop = try c.scope_of.getOrPut(c.arena, at orelse break);
        if (!gop.found_existing) gop.value_ptr.* = scope;
        at = c.f.origin(gop.key_ptr.*);
    }
    return scope;
}

fn pushChild(c: *Context, dst: *model.Unit, parent: *model.Scope, r: Ref, ranges: []const dwarf.File.Range) Allocator.Error!*model.Scope {
    const scope = try pushScope(c, dst, r, ranges);
    scope.parent_scope = parent;
    scope.symbol = parent.symbol;
    if (parent.last_child) |last| last.next_sibling = scope else parent.first_child = scope;
    parent.last_child = scope;
    return scope;
}

/// What the entry `r` holds, in `scope`.
fn children(env: expressions.Env, dst: *model.Unit, scope: *model.Scope, r: Ref, depth: u32) Allocator.Error!void {
    if (depth == max_depth) return;
    const c = env.c;
    const state = &c.unit_states[r.unit];
    var it = c.f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const child: Ref = .{ .unit = r.unit, .die = die };
        switch (c.f.tag(child)) {
            TAG.lexical_block, TAG.try_block, TAG.catch_block => {
                const ranges = try c.codeOf(child);
                // a block without code is no scope, but may hold ones
                const in = if (ranges.len != 0) try pushChild(c, dst, scope, child, ranges) else scope;
                try children(env, dst, in, child, depth + 1);
            },
            TAG.inlined_subroutine => {
                const site_idx = state.sites.find(die) orelse continue;
                const site = &state.sites.list[site_idx];
                const in = try pushChild(c, dst, scope, child, site.ranges);
                in.inline_site = try inlineSite(c, dst, child, site_idx);
                try children(env, dst, in, child, depth + 1);
            },
            TAG.formal_parameter, TAG.variable, TAG.constant => try variables.local(env, scope, child),
            TAG.call_site, TAG.GNU_call_site => if (c.has(.locals)) try call_sites.add(env, child),
            else => {},
        }
    }
}

fn inlineSite(c: *Context, dst: *model.Unit, r: Ref, site_idx: u32) Allocator.Error!*model.InlineSite {
    const f = c.f;
    const state = &c.unit_states[r.unit];
    const s = try dst.inline_sites.push(c.arena, chunk_cap);
    s.name = f.name(r);
    const declared = declaration(f, r);
    if (!declared.eql(r)) s.type = try type_table.fromRef(c, declared);
    if (names.declaredIn(f, r)) |in| {
        if (names.isRecord(f.tag(in))) s.owner = try type_table.fromRef(c, in);
    }
    if (c.has(.inline_line_info)) {
        s.line_table = try units.lineTable(c, state, state.sites.list[site_idx].ranges, try state.sites.covers(c.arena, site_idx));
    }
    return s;
}

/// The scopes of the types declared in functions, now that they are made.
fn placeLocalUdts(c: *Context) void {
    for (c.local_udts.items) |l| {
        var at: ?Ref = l.ref;
        while (at) |a| : (at = c.f.parent(a)) {
            if (c.scope_of.get(a)) |scope| {
                l.udt.container_scope = scope;
                break;
            }
        }
    }
}
