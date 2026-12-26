//! The built-in types, one per RDI basic kind, and the kind of a DWARF
//! base type from its encoding, size and name.

const std = @import("std");
const types = @import("../../types.zig");
const model = @import("../../make/model.zig");

const ATE = std.dwarf.ATE;
const Allocator = std.mem.Allocator;
const TypeKind = types.TypeKind;

const first = @backingInt(TypeKind.first_built_in);
const count = @backingInt(TypeKind.last_built_in) - first + 1;

pub const BuiltIns = struct {
    ptrs: [count]?*model.Type = @splat(null),

    /// Each built-in kind's type, named by its kind, as the converter
    /// from a PDB makes them.
    pub fn push(b: *BuiltIns, arena: Allocator, list: *model.TypeChunkList) Allocator.Error!void {
        for (&b.ptrs, first..) |*ptr, k| {
            const kind: TypeKind = @fromBackingInt(@as(u16, @intCast(k)));
            const ty = try list.push(arena, 512);
            ty.name = kind.name() orelse "";
            ty.kind = kind;
            ty.byte_size = kind.basicSize();
            ptr.* = ty;
        }
    }

    pub fn of(b: *const BuiltIns, kind: TypeKind) ?*model.Type {
        return if (kind.isBuiltIn()) b.ptrs[@backingInt(kind) - first] else null;
    }
};

pub fn signedKind(size: u64) TypeKind {
    return switch (size) {
        1 => .s8,
        2 => .s16,
        4 => .s32,
        8 => .s64,
        16 => .s128,
        32 => .s256,
        64 => .s512,
        else => .null,
    };
}

pub fn unsignedKind(size: u64) TypeKind {
    return switch (size) {
        1 => .u8,
        2 => .u16,
        4 => .u32,
        8 => .u64,
        16 => .u128,
        32 => .u256,
        64 => .u512,
        else => .null,
    };
}

fn floatKind(size: u64, name: []const u8) TypeKind {
    return switch (size) {
        2 => if (std.mem.find(u8, name, "bf") != null) .bf16 else .f16,
        4 => .f32,
        6 => .f48,
        8 => .f64,
        10, 12 => .f80,
        // x64 keeps the x87's 10 bytes in 16
        16 => if (std.mem.find(u8, name, "128") != null) .f128 else .f80,
        else => .null,
    };
}

fn complexKind(size: u64, name: []const u8) TypeKind {
    return switch (size) {
        8 => .complex_f32,
        16 => .complex_f64,
        20, 24 => .complex_f80,
        32 => if (std.mem.find(u8, name, "128") != null) .complex_f128 else .complex_f80,
        else => .null,
    };
}

fn charKind(size: u64, one: TypeKind, two: TypeKind, four: TypeKind) TypeKind {
    return switch (size) {
        1 => one,
        2 => two,
        4 => four,
        else => .null,
    };
}

/// The kind of a base type; null for one RDI has none for.
pub fn kindFromBase(encoding: u64, size: u64, name: []const u8) TypeKind {
    if (std.mem.eql(u8, name, "wchar_t")) return charKind(size, .uchar8, .uchar16, .uchar32);
    return switch (encoding) {
        ATE.boolean => if (size == 1) .bool else unsignedKind(size),
        ATE.signed, ATE.signed_fixed => signedKind(size),
        ATE.unsigned, ATE.unsigned_fixed, ATE.address => unsignedKind(size),
        ATE.signed_char => charKind(size, .char8, .char16, .char32),
        ATE.unsigned_char => charKind(size, .uchar8, .uchar16, .uchar32),
        ATE.UTF, ATE.UCS => charKind(size, .char8, .char16, .char32),
        ATE.float, ATE.imaginary_float => floatKind(size, name),
        ATE.complex_float => complexKind(size, name),
        ATE.decimal_float => switch (size) {
            4 => .decimal32,
            8 => .decimal64,
            16 => .decimal128,
            else => .null,
        },
        else => .null,
    };
}

test "rdi fromdwarf: base types to kinds" {
    const eq = std.testing.expectEqual;
    try eq(TypeKind.char8, kindFromBase(ATE.signed_char, 1, "char"));
    try eq(TypeKind.uchar16, kindFromBase(ATE.unsigned, 2, "wchar_t"));
    try eq(TypeKind.f80, kindFromBase(ATE.float, 16, "long double"));
    try eq(TypeKind.f128, kindFromBase(ATE.float, 16, "__float128"));
    try eq(TypeKind.bool, kindFromBase(ATE.boolean, 1, "_Bool"));
    try eq(TypeKind.u128, kindFromBase(ATE.unsigned, 16, "unsigned __int128"));
    try eq(TypeKind.null, kindFromBase(ATE.signed, 3, "odd"));
}
