//! The built-in types: one per RDI basic kind, the C names CodeView's
//! basic types alias, and a basic type index's type, a pointer to its
//! basic type where the index says so. Ported from the RAD Debugger's
//! `rdi_from_codeview/rdi_from_codeview.c` (`cv2r_convert`, "types pass 4":
//! "build basic types", "build basic type aliases" and "build basic type")
//! at d33d0a49 (MIT; Epic Games Tools).

const std = @import("std");
const codeview = @import("../../../../codeview/__root__.zig");
const format = @import("../../../format.zig");
const types = @import("../../../types.zig");
const model = @import("../../../make/model.zig");
const data_model = @import("../../../make/data_model.zig");
const canonical = @import("../canonical.zig");
const table = @import("table.zig");

const Allocator = std.mem.Allocator;
const TypeKind = types.TypeKind;
const BasicType = codeview.BasicType;

/// "build basic types": each built-in kind's type, named by its kind.
pub fn pushBuiltIns(arena: Allocator, list: *model.TypeChunkList, t: *table.Table) Allocator.Error!void {
    var k = @backingInt(TypeKind.first_built_in);
    while (k <= @backingInt(TypeKind.last_built_in)) : (k += 1) {
        const kind: TypeKind = @fromBackingInt(k);
        const ty = try list.push(arena, 512);
        ty.name = kind.name() orelse "";
        ty.kind = kind;
        ty.byte_size = kind.basicSize();
        t.basic_ptrs[k - @backingInt(TypeKind.first_built_in)] = ty;
    }
}

const Alias = struct { name: []const u8, kind: TypeKind, cv: BasicType };

/// "build basic type aliases": the C names of CodeView's basic types,
/// each an alias of its built-in type, in the data model of Windows on
/// `arch`.
pub fn pushAliases(arena: Allocator, list: *model.TypeChunkList, t: *table.Table, arch: format.Arch, chunk_cap: u64) Allocator.Error!void {
    // the reference passes RDI's architecture where the base layer's is
    // meant, whose codes agree, and has 32-bit Windows as LLP64 too
    const dm: model.DataModel = switch (arch) {
        .x64 => data_model.fromOsArch(.windows, .x86_64),
        .x86 => .ilp32,
        else => .null,
    };
    const aliases = [_]Alias{
        .{ .name = "signed char", .kind = .char8, .cv = .char },
        .{ .name = "short", .kind = data_model.shortTypeKind(dm), .cv = .short },
        .{ .name = "long", .kind = data_model.longTypeKind(dm), .cv = .long },
        .{ .name = "long long", .kind = data_model.longLongTypeKind(dm), .cv = .quad },
        .{ .name = "__int128", .kind = .s128, .cv = .oct },
        .{ .name = "unsigned char", .kind = .uchar8, .cv = .uchar },
        .{ .name = "unsigned short", .kind = data_model.unsignedShortTypeKind(dm), .cv = .ushort },
        .{ .name = "unsigned long", .kind = data_model.unsignedLongTypeKind(dm), .cv = .ulong },
        .{ .name = "unsigned long long", .kind = data_model.unsignedLongLongTypeKind(dm), .cv = .uquad },
        .{ .name = "__uint128", .kind = .u128, .cv = .uoct },
        .{ .name = "bool", .kind = .s8, .cv = .bool8 },
        .{ .name = "__bool16", .kind = .s16, .cv = .bool16 },
        .{ .name = "__bool32", .kind = .s32, .cv = .bool32 },
        .{ .name = "float", .kind = .f32, .cv = .float32 },
        .{ .name = "double", .kind = .f64, .cv = .float64 },
        .{ .name = "long double", .kind = .f80, .cv = .float80 },
        .{ .name = "__float128", .kind = .f128, .cv = .float128 },
        .{ .name = "__float48", .kind = .f48, .cv = .float48 },
        .{ .name = "__float32pp", .kind = .f32pp, .cv = .float32pp },
        .{ .name = "__float16", .kind = .f16, .cv = .float16 },
        .{ .name = "_Complex float", .kind = .complex_f32, .cv = .complex32 },
        .{ .name = "_Complex double", .kind = .complex_f64, .cv = .complex64 },
        .{ .name = "_Complex long double", .kind = .complex_f80, .cv = .complex80 },
        .{ .name = "_Complex __float128", .kind = .complex_f128, .cv = .complex128 },
        .{ .name = "__int8", .kind = .s8, .cv = .int8 },
        .{ .name = "__uint8", .kind = .u8, .cv = .uint8 },
        .{ .name = "__int16", .kind = .s16, .cv = .int16 },
        .{ .name = "__uint16", .kind = .u16, .cv = .uint16 },
        .{ .name = "int", .kind = .s32, .cv = .int32 },
        .{ .name = "int32", .kind = .s32, .cv = .int32 },
        .{ .name = "uint32", .kind = .u32, .cv = .uint32 },
        .{ .name = "__int64", .kind = .s64, .cv = .int64 },
        .{ .name = "__uint64", .kind = .u64, .cv = .uint64 },
        .{ .name = "__int128", .kind = .s128, .cv = .int128 },
        .{ .name = "__uint128", .kind = .u128, .cv = .uint128 },
        .{ .name = "char", .kind = .char8, .cv = .rchar },
        .{ .name = "wchar_t", .kind = .uchar16, .cv = .wchar },
        .{ .name = "char8_t", .kind = .char8, .cv = .char8 },
        .{ .name = "char16_t", .kind = .char16, .cv = .char16 },
        .{ .name = "char32_t", .kind = .char32, .cv = .char32 },
        .{ .name = "__pointer", .kind = data_model.pointerSizeTypeKind(dm), .cv = .ptr },
    };
    for (aliases) |a| {
        const ty = try list.push(arena, chunk_cap);
        ty.kind = .alias;
        ty.name = a.name;
        ty.direct_type = t.builtIn(a.kind);
        ty.byte_size = a.kind.basicSize();
        t.ptrs[@backingInt(a.cv)] = ty;
    }
    t.ptrs[@backingInt(BasicType.hresult)] = t.builtIn(.hresult);
    t.ptrs[@backingInt(BasicType.void)] = t.builtIn(.void);
}

/// "build basic type": the type of basic type index `itype`, its basic
/// type made where no alias has its slot, behind a pointer where the
/// index says so.
pub fn fromBasicItype(arena: Allocator, list: *model.TypeChunkList, t: *table.Table, itype: u32, addr_size: u32) Allocator.Error!?*model.Type {
    const ptr_kind = codeview.kinds.basicPointerKindFromTypeId(itype);
    const code = codeview.kinds.basicTypeFromTypeId(itype);
    const chunk_cap: u64 = t.itype_opl;
    var dst: ?*model.Type = null;
    const basic = blk: {
        if (t.ptrs[@backingInt(code)]) |b| break :blk b;
        const kind = canonical.typeKindFromCvBasicType(code);
        var byte_size = kind.basicSize();
        if (byte_size == 0xFFFFFFFF) byte_size = addr_size;
        const b = try list.push(arena, chunk_cap);
        b.kind = kind;
        b.name = code.typeName();
        b.byte_size = byte_size;
        dst = b;
        break :blk b;
    };
    if (@backingInt(ptr_kind) != 0) {
        const p = try list.push(arena, chunk_cap);
        p.kind = .ptr;
        p.byte_size = addr_size;
        p.direct_type = basic;
        dst = p;
    }
    return dst;
}
