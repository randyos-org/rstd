//! The types and their members, against the test program's source.

const std = @import("std");
const rdi = @import("../../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const Parsed = rdi.Parsed;
const TypeKind = rdi.types.TypeKind;
const TypeNode = rdi.types.TypeNode;

/// The first type of `kind` named `name`.
fn typeNamed(p: *const Parsed, kind: TypeKind, name: []const u8) !TypeNode {
    const nodes = p.table(.type_nodes);
    var i: u64 = 1;
    while (i < nodes.len) : (i += 1) {
        const t = nodes.get(i);
        if (t.kind == kind and std.mem.eql(u8, p.stringFromIdx(t.nameStringIdx()), name)) return t;
    }
    return error.NoType;
}

fn direct(p: *const Parsed, t: TypeNode) TypeNode {
    return p.element(.type_nodes, t.directTypeIdx());
}

fn throughAliases(p: *const Parsed, idx: u32) TypeNode {
    var t = p.element(.type_nodes, idx);
    while (t.kind == .alias) t = direct(p, t);
    return t;
}

fn members(p: *const Parsed, t: TypeNode) rdi.View(rdi.types.Member) {
    const u = p.element(.udts, t.udtIdx());
    return p.table(.members).sub(u.member_first, u.member_count);
}

const Want = struct { []const u8, u32, TypeKind };

fn expectMembers(p: *const Parsed, t: TypeNode, want: []const Want) !void {
    const ms = members(p, t);
    try testing.expectEqual(@as(u64, want.len), ms.len);
    for (want, 0..) |w, i| {
        const m = ms.get(i);
        try testing.expectEqualStrings(w[0], p.stringFromIdx(m.name_string_idx));
        try testing.expectEqual(w[1], m.off);
        try testing.expectEqual(w[2], throughAliases(p, m.type_idx).kind);
        try testing.expectEqual(rdi.types.MemberKind.data_field, m.kind);
    }
}

test "rdi fromdwarf: records, bit fields and enums" {
    for (common.programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;

        const node = try typeNamed(p, .@"struct", "node");
        try testing.expectEqual(@as(u32, 24), node.byte_size);
        try expectMembers(p, node, &.{ .{ "next", 0, .ptr }, .{ "value", 8, .s32 }, .{ "weight", 16, .f64 } });
        // a type made of itself
        const next = p.element(.type_nodes, members(p, node).get(0).type_idx);
        try testing.expectEqual(node.udtIdx(), direct(p, next).udtIdx());
        const udt = p.element(.udts, node.udtIdx());
        const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
        try testing.expectEqual(sf.idx, udt.file_idx);
        try testing.expect(udt.line != 0);

        // the optimizer leaves out the types nothing refers to any more
        const flags = typeNamed(p, .@"struct", "flags") catch |err| if (prog.optimized) continue else return err;
        try testing.expectEqual(@as(u32, 8), flags.byte_size);
        try expectMembers(p, flags, &.{ .{ "low", 0, .bitfield }, .{ "mid", 0, .bitfield }, .{ "top", 0, .bitfield }, .{ "tail", 4, .uchar8 } });
        for ([_][2]u32{ .{ 0, 3 }, .{ 3, 7 }, .{ 10, 5 } }, 0..) |w, i| {
            const b = p.element(.type_nodes, members(p, flags).get(i).type_idx);
            try testing.expectEqual(w[0], b.bitfieldOff());
            try testing.expectEqual(w[1], b.bitfieldSize());
        }

        // the unnamed struct's members are the union's
        const number = try typeNamed(p, .@"union", "number");
        try expectMembers(p, number, &.{ .{ "i", 0, .s32 }, .{ "f", 0, .f32 }, .{ "lo", 0, .s16 }, .{ "hi", 2, .s16 } });

        const shade = try typeNamed(p, .@"enum", "shade");
        try testing.expectEqual(@as(u32, 4), shade.byte_size);
        try testing.expectEqual(TypeKind.s32, throughAliases(p, shade.directTypeIdx()).kind);
        const e = p.element(.udts, shade.udtIdx());
        const vals = p.table(.enum_members).sub(e.member_first, e.member_count);
        const want = [_]struct { []const u8, i64 }{ .{ "shade_none", 0 }, .{ "shade_dark", 5 }, .{ "shade_light", 6 }, .{ "shade_minus", -2 } };
        try testing.expectEqual(@as(u64, want.len), vals.len);
        for (want, 0..) |w, i| {
            try testing.expectEqualStrings(w[0], p.stringFromIdx(vals.get(i).name_string_idx));
            try testing.expectEqual(w[1], @as(i64, @bitCast(vals.get(i).val)));
        }
    }
}

test "rdi fromdwarf: aliases, functions, incomplete types" {
    for (common.programs[0..2]) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        const node_t = try typeNamed(p, .alias, "node_t");
        try testing.expectEqual(TypeKind.@"struct", direct(p, node_t).kind);
        const ptr = direct(p, try typeNamed(p, .alias, "binary_fn"));
        try testing.expectEqual(TypeKind.ptr, ptr.kind);
        const f = direct(p, ptr);
        try testing.expectEqual(TypeKind.function, f.kind);
        try testing.expectEqual(@as(u32, 2), f.count());
        try testing.expectEqual(TypeKind.s32, throughAliases(p, f.directTypeIdx()).kind);
        const params = p.idxRunFromFirstCount(f.paramIdxRunFirst(), f.count());
        for (0..2) |i| try testing.expectEqual(TypeKind.s32, throughAliases(p, params.get(i)).kind);
        const hidden = try typeNamed(p, .incomplete_struct, "hidden");
        try testing.expectEqual(@as(u32, 0), hidden.byte_size);
    }
}

test "rdi fromdwarf: arrays by dimension, and the order of types" {
    for (common.programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        const nodes = p.table(.type_nodes);
        var grids: usize = 0;
        var i: u64 = 1;
        while (i < nodes.len) : (i += 1) {
            const t = nodes.get(i);
            // readers take only types that come before
            if (t.kind != .bitfield and !t.kind.isRecord()) try testing.expect(t.directTypeIdx() < i or t.kind.isBuiltIn());
            if (t.kind != .array or t.count() != 3 or t.byte_size != 24) continue;
            const row = direct(p, t);
            if (row.kind != .array) continue;
            try testing.expectEqual(@as(u32, 4), row.count());
            try testing.expectEqual(TypeKind.s16, throughAliases(p, row.directTypeIdx()).kind);
            grids += 1;
        }
        try testing.expectEqual(@as(usize, 1), grids);
    }
}

test "rdi fromdwarf: C++ namespaces, bases and methods" {
    var conv = try common.convert(common.cpp, 1);
    defer conv.deinit();
    const p = &conv.p;
    const gpa = testing.allocator;
    const Kind = rdi.types.MemberKind;

    const point = try typeNamed(p, .@"struct", "Point");
    const full = try rdi.local.fullyQualifiedType(gpa, p, point);
    defer gpa.free(full);
    try testing.expectEqualStrings("geo::inner::Point", full);
    const side = try typeNamed(p, .@"enum", "Side");
    const side_full = try rdi.local.fullyQualifiedType(gpa, p, side);
    defer gpa.free(side_full);
    try testing.expectEqualStrings("geo::inner::Point::Side", side_full);
    try expectKinds(p, point, &.{ .{ "x", .data_field }, .{ "y", .data_field }, .{ "made", .static_data }, .{ "sum", .method }, .{ "origin", .static_method }, .{ "Side", .nested_type }, .{ "side", .data_field } });
    const sum = p.element(.type_nodes, (try memberNamed(p, point, "sum")).type_idx);
    try testing.expectEqual(TypeKind.method, sum.kind);
    try testing.expectEqual(@as(u32, 1), sum.count());

    const box = try typeNamed(p, .class, "Box");
    const bases = members(p, box);
    try testing.expectEqual(Kind.base, bases.get(0).kind);
    try testing.expectEqual(@as(u32, 0), bases.get(0).off);
    try testing.expectEqual(Kind.base, bases.get(1).kind);
    // the second base lies in the first's tail
    try testing.expectEqual(@as(u32, 12), bases.get(1).off);
    try testing.expectEqual(Kind.virtual_method, (try memberNamed(p, box, "area")).kind);
    try testing.expectEqual(@as(u32, 16), (try memberNamed(p, box, "width")).off);

    const local = try typeNamed(p, .@"struct", "Local");
    try testing.expectEqual(TypeKind.bool, throughAliases(p, members(p, local).get(0).type_idx).kind);
    try testing.expectEqual(TypeKind.uchar16, throughAliases(p, members(p, local).get(1).type_idx).kind);
}

test "rdi fromdwarf: C++ pointers to members" {
    var conv = try common.convert(common.cpp, 1);
    defer conv.deinit();
    const p = &conv.p;
    const all = p.table(.type_nodes);
    var data: usize = 0;
    var functions: usize = 0;
    var i: u64 = 1;
    while (i < all.len) : (i += 1) {
        const t = all.get(i);
        if (t.kind != .member_ptr) continue;
        try testing.expect(t.ownerTypeIdx() < i);
        const owner = p.element(.type_nodes, t.ownerTypeIdx());
        try testing.expectEqual(TypeKind.@"struct", owner.kind);
        try testing.expectEqualStrings("Point", p.stringFromIdx(owner.nameStringIdx()));
        const of = throughAliases(p, t.directTypeIdx());
        if (of.kind == .s32) data += 1 else functions += 1;
        try testing.expectEqual(@as(u32, if (of.kind == .s32) 8 else 16), t.byte_size);
    }
    try testing.expectEqual(@as(usize, 1), data);
    try testing.expectEqual(@as(usize, 1), functions);
}

fn memberNamed(p: *const Parsed, t: TypeNode, name: []const u8) !rdi.types.Member {
    const ms = members(p, t);
    for (0..@intCast(ms.len)) |i| {
        if (std.mem.eql(u8, p.stringFromIdx(ms.get(i).name_string_idx), name)) return ms.get(i);
    }
    return error.NoMember;
}

fn expectKinds(p: *const Parsed, t: TypeNode, want: []const struct { []const u8, rdi.types.MemberKind }) !void {
    try testing.expectEqual(@as(u64, want.len), members(p, t).len);
    for (want) |w| try testing.expectEqual(w[1], (try memberNamed(p, t, w[0])).kind);
}
