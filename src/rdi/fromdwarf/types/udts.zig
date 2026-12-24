//! The records' members, the enums' values, and where each is declared.

const std = @import("std");
const dwarf = @import("../../../dwarf/__root__.zig");
const types = @import("../../types.zig");
const model = @import("../../make/model.zig");
const building = @import("../../make/building.zig");
const context = @import("../context.zig");
const names = @import("../names.zig");
const layout = @import("layout.zig");
const table = @import("table.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Ref = dwarf.File.Ref;

/// Unnamed records in unnamed records are followed no further than this.
const max_depth = 32;

/// Fills in every record and enum made; reading members makes types, which
/// may be more of them.
pub fn build(c: *Context) Allocator.Error!void {
    var i: usize = 0;
    while (i < c.types.pending.items.len) : (i += 1) {
        const p = c.types.pending.items[i];
        const udt = try c.udts.push(c.arena, 1024);
        udt.self_type = p.type;
        p.type.udt = udt;
        if (p.type.kind == .@"enum") try enumVals(c, udt, p.ref) else try members(c, udt, p.ref, 0, 0);
        try declared(c, udt, p.ref);
    }
}

fn declared(c: *Context, udt: *model.Udt, r: Ref) Allocator.Error!void {
    const f = c.f;
    if (f.attr(r, AT.decl_line)) |line| {
        const file = if (f.attr(r, AT.decl_file)) |v| v.toUnsigned() orelse 0 else 0;
        udt.src_file = try c.unit_states[r.unit].files.at(c.arena, &c.src_files, file);
        if (udt.src_file != null) {
            udt.line = std.math.lossyCast(u32, line.toUnsigned() orelse 0);
            if (f.attr(r, AT.decl_column)) |v| udt.col = std.math.lossyCast(u32, v.toUnsigned() orelse 0);
        }
    }
    const in = names.declaredIn(f, r) orelse return;
    const tag = f.tag(in);
    if (names.isNamespace(tag)) {
        udt.container_namespace = try names.namespaceOf(c, in);
    } else if (names.isRecord(tag)) {
        udt.container_type = try table.fromRef(c, in);
    } else if (tag == TAG.subprogram or tag == TAG.lexical_block) {
        try c.local_udts.append(c.arena, .{ .udt = udt, .ref = in });
    }
}

fn enumVals(c: *Context, udt: *model.Udt, r: Ref) Allocator.Error!void {
    var it = c.f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const e: Ref = .{ .unit = r.unit, .die = die };
        if (c.f.tag(e) != TAG.enumerator) continue;
        const v = c.f.attr(e, AT.const_value) orelse continue;
        const val = try building.udtPushEnumVal(c.arena, &c.udts, udt);
        val.name = c.f.name(e);
        val.val = v.toUnsigned() orelse 0;
    }
}

fn push(c: *Context, udt: *model.Udt, kind: types.MemberKind, name: []const u8, ty: ?*model.Type, off: u64) Allocator.Error!void {
    const m = try building.udtPushMember(c.arena, &c.udts, udt);
    m.* = .{ .next = m.next, .kind = kind, .name = name, .type = ty, .off = @truncate(off) };
}

/// The members that the entry `r` has, at `start` in the record of `udt`.
fn members(c: *Context, udt: *model.Udt, r: Ref, start: u64, depth: u32) Allocator.Error!void {
    const f = c.f;
    var it = f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const m: Ref = .{ .unit = r.unit, .die = die };
        const tag = f.tag(m);
        const name = f.name(m);
        switch (tag) {
            // DWARF 5 has a variable for a static one
            TAG.member, TAG.variable => {
                if (tag == TAG.variable or f.units[r.unit].hasFlag(die, AT.external)) {
                    try push(c, udt, .static_data, name, try table.typeOf(c, m), 0);
                } else try field(c, udt, m, start, depth);
            },
            TAG.inheritance => {
                const virtual = if (f.attr(m, AT.virtuality)) |v| (v.toUnsigned() orelse 0) != 0 else false;
                const off = layout.memberOffset(f, m) orelse 0;
                if (virtual) {
                    try push(c, udt, .virtual_base, "", try table.typeOf(c, m), 0);
                } else try push(c, udt, .base, "", try table.typeOf(c, m), start +% off);
            },
            TAG.subprogram => try push(c, udt, methodKind(f, m), name, try table.fromRef(c, m), 0),
            else => if (table.isType(tag) and name.len != 0 and depth == 0) {
                try push(c, udt, .nested_type, name, try table.fromRef(c, m), 0);
            },
        }
    }
}

fn field(c: *Context, udt: *model.Udt, m: Ref, start: u64, depth: u32) Allocator.Error!void {
    const f = c.f;
    const name = f.name(m);
    const ty = try table.typeOf(c, m);
    const size = if (ty) |t| t.byte_size else 0;
    if (layout.bitsOf(f, m, size)) |b| {
        return push(c, udt, .data_field, name, try table.bitfield(c, ty, b.off, b.len), start +% b.at);
    }
    const off = layout.memberOffset(f, m) orelse if (f.attr(m, AT.data_bit_offset)) |v| (v.toUnsigned() orelse 0) / 8 else 0;
    // an unnamed record's members are named as the record's own, as
    // CodeView has them
    if (name.len == 0 and depth < max_depth) {
        if (f.attrTarget(m, AT.type)) |t| {
            if (names.isRecord(f.tag(t))) return members(c, udt, t, start +% off, depth + 1);
        }
    }
    try push(c, udt, .data_field, name, ty, start +% off);
}

fn methodKind(f: *const dwarf.File, m: Ref) types.MemberKind {
    if (f.attr(m, AT.virtuality)) |v| if ((v.toUnsigned() orelse 0) != 0) return .virtual_method;
    return if (table.hasObject(f, m)) .method else .static_method;
}
