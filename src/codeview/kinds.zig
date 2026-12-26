//! CodeView's shared types and small kind tables: type indices, numeric
//! leaf kinds, architectures, basic types, signatures and languages.
//! Ported from the RAD Debugger's `codeview/codeview.h` and the tables of
//! `codeview/codeview.mdesk` at d33d0a49 (MIT; Epic Games Tools); the tables
//! are written out by hand, not generated.

/// `CV_TypeIndex`, and the ids of the IPI stream (`CV_TypeId`, `CV_ItemId`).
pub const TypeIndex = u32;
pub const TypeId = TypeIndex;
pub const ItemId = TypeIndex;
/// `CV_ModIndex`; `mod_index_invalid` is `CV_ModIndex_Invalid`.
pub const ModIndex = u16;
pub const mod_index_invalid: ModIndex = 0xffff;
pub const SectionIndex = u16;
/// A register's CodeView code; what it means depends on the architecture.
pub const Reg = u16;

/// The first index of a type that has a record (`CV_MinComplexTypeIndex`);
/// below it, the index says the basic type itself.
pub const min_complex_type_index: TypeIndex = 0x1000;
/// `cv_type_id_variadic`.
pub const type_id_variadic: TypeId = 0xffffffff;

/// Record alignments (`CV_LeafAlign` and the others).
pub const leaf_align = 1;
pub const symbol_align = 1;
pub const c13_sub_section_align = 4;
pub const file_checksums_align = 4;

/// `CV_NumericKind`: the leaf kinds of a numeric that does not fit in the
/// two bytes of its kind.
pub const NumericKind = enum(u16) {
    char = 0x8000,
    short = 0x8001,
    ushort = 0x8002,
    long = 0x8003,
    ulong = 0x8004,
    float32 = 0x8005,
    float64 = 0x8006,
    float80 = 0x8007,
    float128 = 0x8008,
    quadword = 0x8009,
    uquadword = 0x800a,
    float48 = 0x800b,
    complex32 = 0x800c,
    complex64 = 0x800d,
    complex80 = 0x800e,
    complex128 = 0x800f,
    varstring = 0x8010,
    octword = 0x8017,
    uoctword = 0x8018,
    decimal = 0x8019,
    date = 0x801a,
    utf8string = 0x801b,
    float16 = 0x801c,
    _,
};

/// `CV_Arch`, the machine of a `COMPILE` record.
pub const Arch = enum(u16) {
    @"8080" = 0x00,
    @"8086" = 0x01,
    @"80286" = 0x02,
    @"80386" = 0x03,
    @"80486" = 0x04,
    pentium = 0x05,
    pentiumii = 0x06,
    pentiumiii = 0x07,
    mips = 0x10,
    mips16 = 0x11,
    mips32 = 0x12,
    mips64 = 0x13,
    mipsi = 0x14,
    mipsii = 0x15,
    mipsiii = 0x16,
    mipsiv = 0x17,
    mipsv = 0x18,
    m68000 = 0x20,
    m68010 = 0x21,
    m68020 = 0x22,
    m68030 = 0x23,
    m68040 = 0x24,
    alpha = 0x30,
    alpha_21164 = 0x31,
    alpha_21164a = 0x32,
    alpha_21264 = 0x33,
    alpha_21364 = 0x34,
    ppc601 = 0x40,
    ppc603 = 0x41,
    ppc604 = 0x42,
    ppc620 = 0x43,
    ppcfp = 0x44,
    ppcbe = 0x45,
    sh3 = 0x50,
    sh3e = 0x51,
    sh3dsp = 0x52,
    sh4 = 0x53,
    shmedia = 0x54,
    arm3 = 0x60,
    arm4 = 0x61,
    arm4t = 0x62,
    arm5 = 0x63,
    arm5t = 0x64,
    arm6 = 0x65,
    arm_xmac = 0x66,
    arm_wmmx = 0x67,
    arm7 = 0x68,
    omni = 0x70,
    ia64_1 = 0x80,
    ia64_2 = 0x81,
    cee = 0x90,
    am33 = 0xA0,
    m32r = 0xB0,
    tricore = 0xC0,
    x64 = 0xD0,
    ebc = 0xE0,
    thumb = 0xF0,
    armnt = 0xF4,
    arm64 = 0xF6,
    d3d11_shader = 0x100,
    _,

    pub const ia64: Arch = .ia64_1;
    pub const pentiumpro: Arch = .pentiumii;
    pub const mipsr4000: Arch = .mips;
    pub const alpha_21064: Arch = .alpha;
    pub const amd64: Arch = .x64;
};

/// `CV_AllReg`: register codes every architecture shares.
pub const AllReg = enum(u16) {
    err = 30000,
    teb = 30001,
    timer = 30002,
    efad1 = 30003,
    efad2 = 30004,
    efad3 = 30005,
    vframe = 30006,
    handle = 30007,
    params = 30008,
    locals = 30009,
    tid = 30010,
    env = 30011,
    cmdln = 30012,
    _,
};

/// `CV_BasicType`, the low byte of a type index below
/// `min_complex_type_index`.
pub const BasicType = enum(u8) {
    notype = 0x00,
    abs = 0x01,
    segment = 0x02,
    void = 0x03,
    currency = 0x04,
    nbasicstr = 0x05,
    fbasicstr = 0x06,
    nottrans = 0x07,
    hresult = 0x08,
    char = 0x10,
    short = 0x11,
    long = 0x12,
    quad = 0x13,
    oct = 0x14,
    uchar = 0x20,
    ushort = 0x21,
    ulong = 0x22,
    uquad = 0x23,
    uoct = 0x24,
    bool8 = 0x30,
    bool16 = 0x31,
    bool32 = 0x32,
    bool64 = 0x33,
    float32 = 0x40,
    float64 = 0x41,
    float80 = 0x42,
    float128 = 0x43,
    float48 = 0x44,
    float32pp = 0x45,
    float16 = 0x46,
    complex32 = 0x50,
    complex64 = 0x51,
    complex80 = 0x52,
    complex128 = 0x53,
    bit = 0x60,
    paschar = 0x61,
    bool32ff = 0x62,
    int8 = 0x68,
    uint8 = 0x69,
    rchar = 0x70,
    wchar = 0x71,
    int16 = 0x72,
    uint16 = 0x73,
    int32 = 0x74,
    uint32 = 0x75,
    int64 = 0x76,
    uint64 = 0x77,
    int128 = 0x78,
    uint128 = 0x79,
    char16 = 0x7a,
    char32 = 0x7b,
    char8 = 0x7c,
    ptr = 0xf0,
    _,

    /// The name the reference gives the type in a type's name, empty for
    /// those without one (`cv_type_name_from_basic_type`).
    pub fn typeName(t: BasicType) []const u8 {
        return switch (t) {
            .void => "void",
            .hresult => "HRESULT",
            .char => "CHAR",
            .short => "SHORT",
            .long => "LONG",
            .quad => "QUAD",
            .oct => "OCT",
            .uchar => "UCHAR",
            .ushort => "USHORT",
            .ulong => "ULONG",
            .uquad => "UQUAD",
            .uoct => "UOCT",
            .bool8 => "BOOL8",
            .bool16 => "BOOL16",
            .bool32 => "BOOL32",
            .bool64 => "BOOL64",
            .float32 => "FLOAT32",
            .float64 => "FLOAT64",
            .float80 => "FLOAT80",
            .float128 => "FLOAT128",
            .float48 => "FLOAT48",
            .float32pp => "FLOAT32PP",
            .float16 => "FLOAT16",
            .complex32 => "ComplexF32",
            .complex64 => "ComplexF64",
            .complex80 => "ComplexF80",
            .complex128 => "ComplexF128",
            .bool32ff => "BOOL32FF",
            .int8 => "int8",
            .uint8 => "uint8",
            .rchar, .char8 => "char",
            .wchar => "WCHAR",
            .int16 => "int16",
            .uint16 => "uint16",
            .int32 => "int32",
            .uint32 => "uint32",
            .int64 => "int64",
            .uint64 => "uint64",
            .int128 => "int128",
            .uint128 => "uint128",
            .char16 => "char16",
            .char32 => "char32",
            .ptr => "PTR",
            else => "",
        };
    }
};

/// `CV_BasicPointerKind`, the second byte of a basic type's index.
pub const BasicPointerKind = enum(u8) {
    value = 0x0,
    @"16bit" = 0x1,
    far_16bit = 0x2,
    huge_16bit = 0x3,
    @"32bit" = 0x4,
    @"16_32bit" = 0x5,
    @"64bit" = 0x6,
    _,
};

/// `CV_BasicTypeFromTypeId`.
pub fn basicTypeFromTypeId(ti: TypeIndex) BasicType {
    return @fromBackingInt(@as(u8, @truncate(ti)));
}

/// `CV_BasicPointerKindFromTypeId`.
pub fn basicPointerKindFromTypeId(ti: TypeIndex) BasicPointerKind {
    return @fromBackingInt(@as(u8, @truncate(ti >> 8)));
}

/// `CV_Signature`, the first word of a symbol or C13 stream.
pub const Signature = enum(u32) {
    c6 = 0,
    c7 = 1,
    c11 = 2,
    c13 = 4,
    reserved = 5,
    _,
};

/// `CV_Language`.
pub const Language = enum(u16) {
    c = 0x00,
    cxx = 0x01,
    fortran = 0x02,
    masm = 0x03,
    pascal = 0x04,
    basic = 0x05,
    cobol = 0x06,
    link = 0x07,
    cvtres = 0x08,
    cvtpgd = 0x09,
    csharp = 0x0A,
    vb = 0x0B,
    ilasm = 0x0C,
    java = 0x0D,
    jscript = 0x0E,
    msil = 0x0F,
    hlsl = 0x10,
    _,
};
