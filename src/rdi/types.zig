//! RDI's type records: type kinds, type nodes, user-defined types and
//! their members. Ported from the RAD Debugger's `lib_rdi/rdi.h` and
//! `lib_rdi/rdi.c` (written from `rdi/rdi.mdesk`'s `RDI_TypeKindTable`)
//! at d33d0a49 (MIT; Epic Games Tools).

/// `RDI_TypeKind`. Non-exhaustive: a newer file may have more.
pub const TypeKind = enum(u16) {
    null = 0x0000,
    void = 0x0001,
    handle = 0x0002,
    hresult = 0x0003,
    char8 = 0x0004,
    char16 = 0x0005,
    char32 = 0x0006,
    uchar8 = 0x0007,
    uchar16 = 0x0008,
    uchar32 = 0x0009,
    u8 = 0x000A,
    u16 = 0x000B,
    u32 = 0x000C,
    u64 = 0x000D,
    u128 = 0x000E,
    u256 = 0x000F,
    u512 = 0x0010,
    s8 = 0x0011,
    s16 = 0x0012,
    s32 = 0x0013,
    s64 = 0x0014,
    s128 = 0x0015,
    s256 = 0x0016,
    s512 = 0x0017,
    bool = 0x0018,
    bf16 = 0x0019,
    f16 = 0x001A,
    f32 = 0x001B,
    f32pp = 0x001C,
    f48 = 0x001D,
    f64 = 0x001E,
    f80 = 0x001F,
    f96 = 0x0020,
    f128 = 0x0021,
    complex_f32 = 0x0022,
    complex_f64 = 0x0023,
    complex_f80 = 0x0024,
    complex_f128 = 0x0025,
    decimal32 = 0x0026,
    decimal64 = 0x0027,
    decimal128 = 0x0028,
    variadic = 0x0029,
    modifier = 0x1000,
    ptr = 0x1001,
    lref = 0x1002,
    rref = 0x1003,
    array = 0x1004,
    function = 0x1005,
    method = 0x1006,
    member_ptr = 0x1007,
    @"struct" = 0x2000,
    class = 0x2001,
    @"union" = 0x2002,
    @"enum" = 0x2003,
    alias = 0x2004,
    incomplete_struct = 0x2005,
    incomplete_union = 0x2006,
    incomplete_class = 0x2007,
    incomplete_enum = 0x2008,
    bitfield = 0xF000,
    _,

    pub const first_built_in: TypeKind = .void;
    pub const last_built_in: TypeKind = .variadic;
    pub const first_constructed: TypeKind = .modifier;
    pub const last_constructed: TypeKind = .member_ptr;
    pub const first_user_defined: TypeKind = .@"struct";
    pub const last_record: TypeKind = .@"union";
    pub const first_incomplete: TypeKind = .incomplete_struct;
    pub const last_incomplete: TypeKind = .incomplete_enum;
    pub const first_record: TypeKind = .@"struct";
    pub const last_user_defined: TypeKind = .incomplete_enum;

    fn within(k: TypeKind, first: TypeKind, last: TypeKind) bool {
        return @backingInt(first) <= @backingInt(k) and @backingInt(k) <= @backingInt(last);
    }

    pub fn isBuiltIn(k: TypeKind) bool {
        return k.within(first_built_in, last_built_in);
    }

    pub fn isConstructed(k: TypeKind) bool {
        return k.within(first_constructed, last_constructed);
    }

    pub fn isUserDefined(k: TypeKind) bool {
        return k.within(first_user_defined, last_user_defined);
    }

    pub fn isRecord(k: TypeKind) bool {
        return k.within(first_record, last_record);
    }

    pub fn isIncomplete(k: TypeKind) bool {
        return k.within(first_incomplete, last_incomplete);
    }

    /// The X-list's name ("UChar8"); null for `null` and unknown kinds.
    /// `rdi_string_from_type_kind`.
    pub fn name(k: TypeKind) ?[]const u8 {
        return switch (k) {
            .null, _ => null,
            .void => "Void",
            .handle => "Handle",
            .hresult => "HResult",
            .char8 => "Char8",
            .char16 => "Char16",
            .char32 => "Char32",
            .uchar8 => "UChar8",
            .uchar16 => "UChar16",
            .uchar32 => "UChar32",
            .u8 => "U8",
            .u16 => "U16",
            .u32 => "U32",
            .u64 => "U64",
            .u128 => "U128",
            .u256 => "U256",
            .u512 => "U512",
            .s8 => "S8",
            .s16 => "S16",
            .s32 => "S32",
            .s64 => "S64",
            .s128 => "S128",
            .s256 => "S256",
            .s512 => "S512",
            .bool => "Bool",
            .bf16 => "BF16",
            .f16 => "F16",
            .f32 => "F32",
            .f32pp => "F32PP",
            .f48 => "F48",
            .f64 => "F64",
            .f80 => "F80",
            .f96 => "F96",
            .f128 => "F128",
            .complex_f32 => "ComplexF32",
            .complex_f64 => "ComplexF64",
            .complex_f80 => "ComplexF80",
            .complex_f128 => "ComplexF128",
            .decimal32 => "Decimal32",
            .decimal64 => "Decimal64",
            .decimal128 => "Decimal128",
            .variadic => "Variadic",
            .modifier => "Modifier",
            .ptr => "Ptr",
            .lref => "LRef",
            .rref => "RRef",
            .array => "Array",
            .function => "Function",
            .method => "Method",
            .member_ptr => "MemberPtr",
            .@"struct" => "Struct",
            .class => "Class",
            .@"union" => "Union",
            .@"enum" => "Enum",
            .alias => "Alias",
            .incomplete_struct => "IncompleteStruct",
            .incomplete_union => "IncompleteUnion",
            .incomplete_class => "IncompleteClass",
            .incomplete_enum => "IncompleteEnum",
            .bitfield => "Bitfield",
        };
    }

    /// The byte size of a basic kind, 0 for others and 0xFFFFFFFF for
    /// `handle`. `rdi_size_from_basic_type_kind`.
    pub fn basicSize(k: TypeKind) u32 {
        return switch (k) {
            .handle => 0xFFFFFFFF,
            .char8, .uchar8, .u8, .s8, .bool => 1,
            .char16, .uchar16, .u16, .s16, .bf16, .f16 => 2,
            .hresult, .char32, .uchar32, .u32, .s32, .f32, .f32pp, .decimal32 => 4,
            .f48 => 6,
            .u64, .s64, .f64, .complex_f32, .decimal64 => 8,
            .f80 => 10,
            .f96 => 12,
            .u128, .s128, .f128, .complex_f64, .decimal128 => 16,
            .complex_f80 => 20,
            .u256, .s256, .complex_f128 => 32,
            .u512, .s512 => 64,
            else => 0,
        };
    }
};

/// `RDI_TypeModifierFlags`.
pub const TypeModifierFlags = struct {
    pub const @"const": u16 = 1 << 0;
    pub const @"volatile": u16 = 1 << 1;
    pub const restrict: u16 = 1 << 2;
    /// The flags in X-list order, with their names.
    pub const names = [_]struct { u16, []const u8 }{ .{ @"const", "Const" }, .{ @"volatile", "Volatile" }, .{ restrict, "Restrict" } };
};

/// `RDI_TypeNode`. The reference's union of per-kind fields is `payload`,
/// read and written through the accessors below.
pub const TypeNode = extern struct {
    kind: TypeKind = .null,
    flags: u16 = 0,
    byte_size: u32 = 0,
    payload: [3]u32 = @splat(0),

    /// `built_in.name_string_idx`, `user_defined.name_string_idx`.
    pub fn nameStringIdx(t: TypeNode) u32 {
        return t.payload[0];
    }

    /// `constructed.direct_type_idx`, `bitfield.direct_type_idx`; for a
    /// user-defined kind, `user_defined.direct_type_idx`.
    pub fn directTypeIdx(t: TypeNode) u32 {
        return if (t.kind.isUserDefined()) t.payload[1] else t.payload[0];
    }

    /// `constructed.count`.
    pub fn count(t: TypeNode) u32 {
        return t.payload[1];
    }

    /// `constructed.param_idx_run_first` (functions and methods),
    /// `constructed.owner_type_idx` (member pointers).
    pub fn paramIdxRunFirst(t: TypeNode) u32 {
        return t.payload[2];
    }

    pub const ownerTypeIdx = paramIdxRunFirst;

    /// `user_defined.udt_idx`.
    pub fn udtIdx(t: TypeNode) u32 {
        return t.payload[2];
    }

    /// `bitfield.off`.
    pub fn bitfieldOff(t: TypeNode) u32 {
        return t.payload[1];
    }

    /// `bitfield.size`.
    pub fn bitfieldSize(t: TypeNode) u32 {
        return t.payload[2];
    }

    /// The fields of `constructed`.
    pub fn constructed(direct_type_idx: u32, n: u32, param_idx_run_first_or_owner: u32) [3]u32 {
        return .{ direct_type_idx, n, param_idx_run_first_or_owner };
    }

    /// The fields of `user_defined`.
    pub fn userDefined(name_string_idx: u32, direct_type_idx: u32, udt_idx: u32) [3]u32 {
        return .{ name_string_idx, direct_type_idx, udt_idx };
    }

    /// The fields of `bitfield`.
    pub fn bitfield(direct_type_idx: u32, off: u32, size: u32) [3]u32 {
        return .{ direct_type_idx, off, size };
    }
};

/// `RDI_UDTFlags`.
pub const UdtFlags = struct {
    pub const enum_members: u8 = 1 << 0;
    pub const names = [_]struct { u8, []const u8 }{.{ enum_members, "EnumMembers" }};
};

/// `RDI_UDT`.
pub const Udt = extern struct {
    self_type_idx: u32 = 0,
    flags: u8 = 0,
    container_flags: u8 = 0,
    reserved_0: u16 = 0,
    member_first: u32 = 0,
    member_count: u32 = 0,
    file_idx: u32 = 0,
    line: u32 = 0,
    col: u32 = 0,
    container_idx: u32 = 0,
};

/// `RDI_MemberKind`.
pub const MemberKind = enum(u16) {
    null = 0x0000,
    data_field = 0x0001,
    static_data = 0x0002,
    method = 0x0100,
    static_method = 0x0101,
    virtual_method = 0x0102,
    vtable_ptr = 0x0200,
    base = 0x0201,
    virtual_base = 0x0202,
    nested_type = 0x0300,
    _,

    /// The X-list's name ("DataField"); null for an unknown kind.
    pub fn name(k: MemberKind) ?[]const u8 {
        return switch (k) {
            .null => "NULL",
            .data_field => "DataField",
            .static_data => "StaticData",
            .method => "Method",
            .static_method => "StaticMethod",
            .virtual_method => "VirtualMethod",
            .vtable_ptr => "VTablePtr",
            .base => "Base",
            .virtual_base => "VirtualBase",
            .nested_type => "NestedType",
            _ => null,
        };
    }
};

/// `RDI_Member`.
pub const Member = extern struct {
    kind: MemberKind = .null,
    pad: u16 = 0,
    name_string_idx: u32 = 0,
    type_idx: u32 = 0,
    off: u32 = 0,
};

/// `RDI_EnumMember`.
pub const EnumMember = extern struct {
    name_string_idx: u32 = 0,
    pad: u32 = 0,
    val: u64 = 0,
};
