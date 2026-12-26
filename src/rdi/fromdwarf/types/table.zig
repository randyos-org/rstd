//! The types: each entry's made when first asked for, the types it is made
//! of before it, which is the order RDI's readers need. A type that is the
//! same in many units is made once. The members of records come after, in
//! `udts.zig`, so that types may refer to each other in circles.

const std = @import("std");
const dwarf = @import("../../../dwarf/__root__.zig");
const types = @import("../../types.zig");
const model = @import("../../make/model.zig");
const context = @import("../context.zig");
const names = @import("../names.zig");
const basics = @import("basics.zig");
const layout = @import("layout.zig");

const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Ref = dwarf.File.Ref;
const Type = model.Type;
const Flags = types.TypeModifierFlags;

/// A type made of others deeper than this ends as none.
const max_depth = 256;

/// What makes two types the same, those they are made of being so already.
/// Names, parameters and members are by hash.
const Key = struct {
    kind: types.TypeKind,
    byte_size: u32 = 0,
    flags: u32 = 0,
    off: u32 = 0,
    count: u32 = 0,
    name: u64 = 0,
    direct: ?*const Type = null,
    rest: u64 = 0,
};

/// A record or enum whose members are still to be read from its entry.
pub const Pending = struct { type: *Type, ref: Ref };

pub const Table = struct {
    list: model.TypeChunkList = .{},
    built_ins: basics.BuiltIns = .{},
    by_ref: std.AutoHashMapUnmanaged(Ref, ?*Type) = .empty,
    by_key: std.AutoHashMapUnmanaged(Key, *Type) = .empty,
    /// The first definition of each record and enum by its qualified name.
    definitions: std.StringHashMapUnmanaged(Ref) = .empty,
    pending: std.ArrayList(Pending) = .empty,
    depth: u32 = 0,
};

fn isUserDefined(tag: u64) bool {
    return names.isRecord(tag) or tag == TAG.enumeration_type;
}

pub fn isType(tag: u64) bool {
    return isUserDefined(tag) or switch (tag) {
        TAG.base_type,
        TAG.unspecified_type,
        TAG.pointer_type,
        TAG.reference_type,
        TAG.rvalue_reference_type,
        TAG.const_type,
        TAG.volatile_type,
        TAG.restrict_type,
        TAG.atomic_type,
        TAG.typedef,
        TAG.template_alias,
        TAG.array_type,
        TAG.subroutine_type,
        TAG.ptr_to_member_type,
        => true,
        else => false,
    };
}

/// Every type of every unit, in the image's order.
pub fn build(c: *Context) Allocator.Error!void {
    if (!c.has(.types)) return;
    const f = c.f;
    try c.types.built_ins.push(c.arena, &c.types.list);
    for (f.units, 0..) |*u, ui| {
        for (u.dies, 0..) |*d, di| {
            if (!isUserDefined(d.tag())) continue;
            const r: Ref = .{ .unit = @intCast(ui), .die = @intCast(di) };
            if (u.hasFlag(r.die, AT.declaration) or f.name(r).len == 0) continue;
            const gop = try c.types.definitions.getOrPut(c.arena, try names.qualified(c, r));
            if (!gop.found_existing) gop.value_ptr.* = r;
        }
    }
    for (f.units, 0..) |*u, ui| {
        for (u.dies, 0..) |*d, di| {
            if (isType(d.tag())) _ = try fromRef(c, .{ .unit = @intCast(ui), .die = @intCast(di) });
        }
    }
}

/// The type that the entry's `DW_AT_type` names; void where it has none,
/// null where that type does not read.
pub fn typeOf(c: *Context, r: Ref) Allocator.Error!?*Type {
    const found = c.f.find(r, AT.type) orelse return c.types.built_ins.of(.void);
    return fromRef(c, c.f.target(found.ref.unit, found.value) orelse return null);
}

/// The type of a type's entry, null where RDI has none for it.
pub fn fromRef(c: *Context, r: Ref) Allocator.Error!?*Type {
    if (!c.has(.types)) return null;
    const t = &c.types;
    const gop = try t.by_ref.getOrPut(c.arena, r);
    if (gop.found_existing) return gop.value_ptr.*;
    // what an entry made of itself finds
    gop.value_ptr.* = null;
    if (t.depth == max_depth) return null;
    t.depth += 1;
    defer t.depth -= 1;
    const ty = try make(c, r);
    try t.by_ref.put(c.arena, r, ty);
    return ty;
}

fn make(c: *Context, r: Ref) Allocator.Error!?*Type {
    const f = c.f;
    const tag = f.tag(r);
    switch (tag) {
        TAG.base_type => return base(c, r),
        TAG.unspecified_type => return alias(c, f.name(r), c.types.built_ins.of(.void)),
        TAG.pointer_type => return pointer(c, .ptr, try typeOf(c, r)),
        TAG.reference_type => return pointer(c, .lref, try typeOf(c, r)),
        TAG.rvalue_reference_type => return pointer(c, .rref, try typeOf(c, r)),
        TAG.ptr_to_member_type => return memberPointer(c, r),
        TAG.const_type => return modifier(c, Flags.@"const", try typeOf(c, r)),
        TAG.volatile_type => return modifier(c, Flags.@"volatile", try typeOf(c, r)),
        TAG.restrict_type => return modifier(c, Flags.restrict, try typeOf(c, r)),
        TAG.atomic_type, TAG.immutable_type, TAG.packed_type, TAG.shared_type => return typeOf(c, r),
        // a range is a type of its own in Ada and Pascal
        TAG.subrange_type => return typeOf(c, r),
        TAG.typedef, TAG.template_alias => return alias(c, f.name(r), try typeOf(c, r)),
        TAG.array_type => return array(c, r),
        TAG.subroutine_type, TAG.subprogram => return function(c, r),
        else => return if (isUserDefined(tag)) userDefined(c, r) else null,
    }
}

/// The type of `key`, made with what the caller fills in where it is new.
const Pushed = struct { type: *Type, new: bool };

fn push(c: *Context, key: Key) Allocator.Error!Pushed {
    const gop = try c.types.by_key.getOrPut(c.arena, key);
    if (gop.found_existing) return .{ .type = gop.value_ptr.*, .new = false };
    const ty = try c.types.list.push(c.arena, 4096);
    ty.kind = key.kind;
    ty.byte_size = key.byte_size;
    ty.flags = key.flags;
    ty.off = key.off;
    ty.count = key.count;
    ty.direct_type = @constCast(key.direct);
    gop.value_ptr.* = ty;
    return .{ .type = ty, .new = true };
}

pub fn hashName(name: []const u8) u64 {
    return std.hash.Wyhash.hash(0, name);
}

fn sizeOf(ty: ?*const Type) u32 {
    return if (ty) |t| t.byte_size else 0;
}

fn number(c: *const Context, r: Ref, which: u64) ?u64 {
    return (c.f.attr(r, which) orelse return null).toUnsigned();
}

fn base(c: *Context, r: Ref) Allocator.Error!?*Type {
    const name = c.f.name(r);
    var size = number(c, r, AT.byte_size) orelse 0;
    if (size == 0) size = ((number(c, r, AT.bit_size) orelse 0) +| 7) / 8;
    const built_in = c.types.built_ins.of(basics.kindFromBase(number(c, r, AT.encoding) orelse 0, size, name)) orelse return null;
    const p = try push(c, .{ .kind = .alias, .name = hashName(name), .direct = built_in, .byte_size = std.math.lossyCast(u32, size) });
    p.type.name = name;
    return p.type;
}

fn alias(c: *Context, name: []const u8, direct: ?*Type) Allocator.Error!?*Type {
    const p = try push(c, .{ .kind = .alias, .name = hashName(name), .direct = direct, .byte_size = sizeOf(direct) });
    p.type.name = name;
    return p.type;
}

fn pointer(c: *Context, kind: types.TypeKind, direct: ?*Type) Allocator.Error!?*Type {
    return (try push(c, .{ .kind = kind, .direct = direct, .byte_size = c.addressSize() })).type;
}

/// A pointer to a function that is a member has what to add to the object's
/// address after the function's (the Itanium C++ ABI, 2.3).
fn memberPointer(c: *Context, r: Ref) Allocator.Error!?*Type {
    const direct = try typeOf(c, r);
    const owner = if (c.f.attrTarget(r, AT.containing_type)) |t| try fromRef(c, t) else null;
    const of_function = if (direct) |d| d.kind == .function or d.kind == .method else false;
    const p = try push(c, .{ .kind = .member_ptr, .direct = direct, .byte_size = @as(u32, c.addressSize()) * @as(u32, if (of_function) 2 else 1), .rest = @intFromPtr(owner) });
    p.type.owner_type = owner;
    return p.type;
}

/// A modifier of a modified type is one with both's flags.
fn modifier(c: *Context, flags: u32, direct: ?*Type) Allocator.Error!?*Type {
    var of = direct;
    var all = flags;
    if (direct) |d| if (d.kind == .modifier) {
        all |= d.flags;
        of = d.direct_type;
    };
    return (try push(c, .{ .kind = .modifier, .flags = all, .direct = of, .byte_size = sizeOf(of) })).type;
}

/// `len` bits of an integer of type `direct` from bit `off` on.
pub fn bitfield(c: *Context, direct: ?*Type, off: u32, len: u32) Allocator.Error!?*Type {
    return (try push(c, .{ .kind = .bitfield, .direct = direct, .off = off, .count = len, .byte_size = sizeOf(direct) })).type;
}

/// An array of each dimension, the last the innermost.
fn array(c: *Context, r: Ref) Allocator.Error!?*Type {
    var ty = try typeOf(c, r);
    var dims: [32]u32 = undefined;
    var n: usize = 0;
    var it = c.f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const d: Ref = .{ .unit = r.unit, .die = die };
        const count: u32 = switch (c.f.tag(d)) {
            TAG.subrange_type, TAG.generic_subrange => dimension(c, d),
            TAG.enumeration_type => enumerators(c, d),
            else => continue,
        };
        if (n == dims.len) break;
        dims[n] = count;
        n += 1;
    }
    // a dimension that is not known
    if (n == 0) {
        dims[0] = 0;
        n = 1;
    }
    while (n > 0) {
        n -= 1;
        const size = std.math.lossyCast(u32, @as(u64, sizeOf(ty)) * dims[n]);
        ty = (try push(c, .{ .kind = .array, .direct = ty, .count = dims[n], .byte_size = size })).type;
    }
    return ty;
}

/// How many elements a range has; 0 where that is not a constant.
fn dimension(c: *const Context, d: Ref) u32 {
    if (number(c, d, AT.count)) |n| return std.math.lossyCast(u32, n);
    const upper = c.f.attr(d, AT.upper_bound) orelse return 0;
    // an empty array's upper bound is -1, in whichever form
    const hi = upper.toUnsigned() orelse return 0;
    const lower = c.f.attr(d, AT.lower_bound);
    const lo: i64 = if (lower) |v| v.toSigned() orelse 0 else 0;
    const n = hi +% 1 -% @as(u64, @bitCast(lo));
    return if (n > std.math.maxInt(i64)) 0 else std.math.lossyCast(u32, n);
}

fn enumerators(c: *const Context, r: Ref) u32 {
    var n: u32 = 0;
    var it = c.f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        if (c.f.tag(.{ .unit = r.unit, .die = die }) == TAG.enumerator) n += 1;
    }
    return n;
}

fn hasParameters(f: *const dwarf.File, r: Ref) bool {
    var it = f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const tag = f.tag(.{ .unit = r.unit, .die = die });
        if (tag == TAG.formal_parameter or tag == TAG.unspecified_parameters) return true;
    }
    return false;
}

/// Whether a subprogram or a subroutine type has an object: it says so,
/// or its first parameter is one the source does not write.
pub fn hasObject(f: *const dwarf.File, r: Ref) bool {
    if (f.find(r, AT.object_pointer) != null) return true;
    var it = f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        if (f.tag(.{ .unit = r.unit, .die = die }) != TAG.formal_parameter) continue;
        return f.units[r.unit].hasFlag(die, AT.artificial);
    }
    return false;
}

/// The type of a subroutine type or of a subprogram, which has no entry of
/// its own. One with an object is a method with it as its first parameter.
fn function(c: *Context, r: Ref) Allocator.Error!?*Type {
    const f = c.f;
    const result = try typeOf(c, r);
    // a definition may leave the parameters to its declaration
    var from = r;
    for (0..8) |_| {
        if (hasParameters(f, from)) break;
        from = f.origin(from) orelse break;
    }
    var params: std.ArrayList(?*Type) = .empty;
    var hash: std.hash.Wyhash = .init(0);
    var it = f.units[from.unit].children(from.die);
    while (it.next()) |die| {
        const p: Ref = .{ .unit = from.unit, .die = die };
        const ty = switch (f.tag(p)) {
            TAG.formal_parameter => try typeOf(c, p),
            TAG.unspecified_parameters => c.types.built_ins.of(.variadic),
            else => continue,
        };
        try params.append(c.arena, ty);
        hash.update(std.mem.asBytes(&ty));
    }
    const p = try push(c, .{
        .kind = if (hasObject(f, from)) .method else .function,
        .direct = result,
        .count = std.math.lossyCast(u32, params.items.len),
        .byte_size = c.addressSize(),
        .rest = hash.final(),
    });
    if (p.new) p.type.param_types = params.items;
    return p.type;
}

fn completeKind(tag: u64) types.TypeKind {
    return switch (tag) {
        TAG.class_type, TAG.interface_type => .class,
        TAG.union_type => .@"union",
        TAG.enumeration_type => .@"enum",
        else => .@"struct",
    };
}

fn incompleteKind(tag: u64) types.TypeKind {
    return switch (tag) {
        TAG.class_type, TAG.interface_type => .incomplete_class,
        TAG.union_type => .incomplete_union,
        TAG.enumeration_type => .incomplete_enum,
        else => .incomplete_struct,
    };
}

/// A record or an enum, a declaration being the definition of its name
/// where the image has one.
fn userDefined(c: *Context, r: Ref) Allocator.Error!?*Type {
    const f = c.f;
    const tag = f.tag(r);
    // the type is in a unit of its own
    if (f.attrTarget(r, AT.signature)) |t| if (!t.eql(r)) return fromRef(c, t);
    const name = f.name(r);
    const full_name = try names.qualified(c, r);
    if (f.units[r.unit].hasFlag(r.die, AT.declaration)) {
        if (name.len != 0) if (c.types.definitions.get(full_name)) |d| {
            if ((f.tag(d) == TAG.enumeration_type) == (tag == TAG.enumeration_type)) return fromRef(c, d);
        };
        const p = try push(c, .{ .kind = incompleteKind(tag), .name = hashName(full_name) });
        p.type.name = name;
        return p.type;
    }
    const direct = if (tag == TAG.enumeration_type) try enumBase(c, r) else null;
    const p = try push(c, .{
        .kind = completeKind(tag),
        .byte_size = std.math.lossyCast(u32, number(c, r, AT.byte_size) orelse sizeOf(direct)),
        .name = hashName(full_name),
        .direct = direct,
        .rest = try layout.hash(c, r, name.len == 0),
    });
    p.type.name = name;
    if (p.new and c.has(.udts)) try c.types.pending.append(c.arena, .{ .type = p.type, .ref = r });
    return p.type;
}

/// The integer an enum is, by its size and its values where it does not
/// say.
fn enumBase(c: *Context, r: Ref) Allocator.Error!?*Type {
    if (c.f.attr(r, AT.type) != null) return typeOf(c, r);
    const size = number(c, r, AT.byte_size) orelse 4;
    var it = c.f.units[r.unit].children(r.die);
    while (it.next()) |die| {
        const v = c.f.attr(.{ .unit = r.unit, .die = die }, AT.const_value) orelse continue;
        switch (v) {
            .signed => |x| if (x < 0) return c.types.built_ins.of(basics.signedKind(size)),
            else => {},
        }
    }
    return c.types.built_ins.of(basics.unsignedKind(size));
}
