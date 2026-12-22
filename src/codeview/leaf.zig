//! The fixed headers of CodeView's type and id records (leaves), each
//! followed in the record by what its comment says, and their flags and
//! kinds. Ported from the RAD Debugger's `codeview/codeview.h` ("Leaf"
//! types) at d33d0a49 (MIT; Epic Games Tools). Fields are byte-aligned, as
//! the records are packed.

const kinds = @import("kinds.zig");
const Guid = @import("../pe/format.zig").Guid;

const TypeId = kinds.TypeId;
const ItemId = kinds.ItemId;

/// `CV_TypeId_Variadic`.
pub const type_id_variadic: TypeId = 0;

/// `CV_HFAKind`.
pub const HFAKind = enum(u8) { none, float, double, other, _ };

/// `CV_MoComUDTKind`.
pub const MoComUDTKind = enum(u8) { none, ref, value, interface, _ };

/// `CV_TypeProps` (16 bits; `CV_TypeProps32` for STRUCT2). Bits 11 and 12
/// are the HFA kind, 14 and 15 the MoCOM kind (`hfa`, `mocom`).
pub const TypeProps = struct {
    pub const @"packed": u32 = 1 << 0;
    pub const has_constructors_destructors: u32 = 1 << 1;
    pub const overloaded_operators: u32 = 1 << 2;
    pub const is_nested: u32 = 1 << 3;
    pub const contains_nested: u32 = 1 << 4;
    pub const overloaded_assignment: u32 = 1 << 5;
    pub const overloaded_casting: u32 = 1 << 6;
    pub const fwd_ref: u32 = 1 << 7;
    pub const scoped: u32 = 1 << 8;
    pub const has_unique_name: u32 = 1 << 9;
    pub const sealed: u32 = 1 << 10;
    pub const intrinsic: u32 = 1 << 13;

    /// `CV_TypeProps_Extract_HFA`.
    pub fn hfa(props: u32) HFAKind {
        return @fromBackingInt(@as(u8, @intCast((props >> 11) & 3)));
    }
    /// `CV_TypeProps_Extract_MOCOM`.
    pub fn mocom(props: u32) MoComUDTKind {
        return @fromBackingInt(@as(u8, @intCast((props >> 14) & 3)));
    }
};

/// `CV_PointerKind`.
pub const PointerKind = enum(u8) {
    near,
    far,
    huge,
    base_seg,
    base_val,
    base_seg_val,
    base_addr,
    base_seg_addr,
    base_type,
    base_self,
    near32,
    far32,
    @"64",
    _,
};

/// `CV_PointerMode`.
pub const PointerMode = enum(u8) { ptr, lref, ptr_mem, ptr_method, rref, _ };

/// `CV_MemberPointerKind`.
pub const MemberPointerKind = enum(u16) {
    undef,
    data_single,
    data_multiple,
    data_virtual,
    data_general,
    func_single,
    func_multiple,
    func_virtual,
    func_general,
    _,
};

/// `CV_VirtualTableShape`.
pub const VirtualTableShape = enum(u32) { near, far, thin, outer, meta, near32, far32, _ };

/// `CV_MethodProp`.
pub const MethodProp = enum(u8) { vanilla, virtual, static, friend, intro, pure_virtual, pure_intro, _ };

/// `CV_MemberAccess`.
pub const MemberAccess = enum(u8) { null, private, protected, public, _ };

/// `CV_FieldAttribs`. Bits 0 and 1 are the access, 2 to 4 the method
/// property (`access`, `methodProp`).
pub const FieldAttribs = struct {
    pub const pseudo: u16 = 1 << 5;
    pub const no_inherit: u16 = 1 << 6;
    pub const no_construct: u16 = 1 << 7;
    pub const compiler_generated: u16 = 1 << 8;
    pub const sealed: u16 = 1 << 9;

    /// `CV_FieldAttribs_Extract_Access`.
    pub fn access(attribs: u16) MemberAccess {
        return @fromBackingInt(@as(u8, @intCast(attribs & 3)));
    }
    /// `CV_FieldAttribs_Extract_MethodProp`.
    pub fn methodProp(attribs: u16) MethodProp {
        return @fromBackingInt(@as(u8, @intCast((attribs >> 2) & 7)));
    }
};

/// `CV_LabelKind`.
pub const LabelKind = enum(u16) { near = 0, far = 4, _ };

/// `CV_FunctionAttribs`.
pub const FunctionAttribs = struct {
    pub const cxx_return_udt: u8 = 1 << 0;
    pub const constructor: u8 = 1 << 1;
    pub const constructor_vbase: u8 = 1 << 2;
};

/// `CV_CallKind`.
pub const CallKind = enum(u8) {
    near_c,
    far_c,
    near_pascal,
    far_pascal,
    near_fast,
    far_fast,
    unused,
    near_std,
    far_std,
    near_sys,
    far_sys,
    this,
    mips,
    generic,
    alpha,
    ppc,
    hitachi_super_h,
    arm,
    am33,
    tri_core,
    hitachi_super_h5,
    m32r,
    clr,
    @"inline",
    near_vector,
    _,
};

/// PRECOMP; then the name.
pub const PreComp = extern struct {
    start_index: u32 align(1),
    count: u32 align(1),
    sig: u32 align(1),
};

/// ENDPRECOMP.
pub const EndPreComp = extern struct {
    sig: u32 align(1),
};

/// TYPESERVER; then the name.
pub const TypeServer = extern struct {
    sig: u32 align(1),
    age: u32 align(1),
};

/// TYPESERVER2; then the name.
pub const TypeServer2 = extern struct {
    sig70: Guid align(1),
    age: u32 align(1),
};

/// SKIP.
pub const Skip = extern struct {
    itype: TypeId align(1),
};

/// VTSHAPE; then `count` four-bit shapes.
pub const VTShape = extern struct {
    count: u16 align(1),
};

/// LABEL.
pub const Label = extern struct {
    kind: LabelKind align(1),
};

/// `CV_ModifierFlags`.
pub const ModifierFlags = struct {
    pub const @"const": u16 = 1 << 0;
    pub const @"volatile": u16 = 1 << 1;
    pub const unaligned: u16 = 1 << 2;
};

/// MODIFIER.
pub const Modifier = extern struct {
    itype: TypeId align(1),
    flags: u16 align(1),
};

/// `CV_PointerAttribs`. Bits 0 to 4 are the kind, 5 to 7 the mode, 13 to
/// 18 the size (`kind`, `mode`, `size`).
pub const PointerAttribs = struct {
    pub const is_flat: u32 = 1 << 8;
    pub const @"volatile": u32 = 1 << 9;
    pub const @"const": u32 = 1 << 10;
    pub const unaligned: u32 = 1 << 11;
    pub const restricted: u32 = 1 << 12;
    pub const mocom: u32 = 1 << 19;
    pub const lref: u32 = 1 << 21;
    pub const rref: u32 = 1 << 22;

    /// `CV_PointerAttribs_Extract_Kind`.
    pub fn kind(a: u32) PointerKind {
        return @fromBackingInt(@as(u8, @intCast(a & 0x1f)));
    }
    /// `CV_PointerAttribs_Extract_Mode`.
    pub fn mode(a: u32) PointerMode {
        return @fromBackingInt(@as(u8, @intCast((a >> 5) & 7)));
    }
    /// `CV_PointerAttribs_Extract_Size`.
    pub fn size(a: u32) u32 {
        return (a >> 13) & 0x3f;
    }
};

/// POINTER; a member pointer is followed by its class's type.
pub const Pointer = extern struct {
    itype: TypeId align(1),
    attribs: u32 align(1),
};

/// PROCEDURE.
pub const Procedure = extern struct {
    ret_itype: TypeId align(1),
    call_kind: CallKind align(1),
    attribs: u8 align(1),
    arg_count: u16 align(1),
    arg_itype: TypeId align(1),
};

/// MFUNCTION.
pub const MFunction = extern struct {
    ret_itype: TypeId align(1),
    class_itype: TypeId align(1),
    this_itype: TypeId align(1),
    call_kind: CallKind align(1),
    attribs: u8 align(1),
    arg_count: u16 align(1),
    arg_itype: TypeId align(1),
    this_adjust: i32 align(1),
};

/// ARGLIST; then `count` type indices.
pub const ArgList = extern struct {
    count: u32 align(1),
};

/// BITFIELD.
pub const BitField = extern struct {
    itype: TypeId align(1),
    len: u8 align(1),
    pos: u8 align(1),
};

/// One member of a METHODLIST, followed by a four-byte virtual base offset
/// for an intro or pure intro method.
pub const MethodListMember = extern struct {
    attribs: u16 align(1),
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// INDEX: the field list continues in `itype`.
pub const Index = extern struct {
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// ARRAY; then the size as a numeric.
pub const Array = extern struct {
    entry_itype: TypeId align(1),
    index_itype: TypeId align(1),
};

/// CLASS, STRUCTURE, INTERFACE; then the size as a numeric, the name and
/// the unique name.
pub const Struct = extern struct {
    count: u16 align(1),
    props: u16 align(1),
    field_itype: TypeId align(1),
    derived_itype: TypeId align(1),
    vshape_itype: TypeId align(1),
};

/// UNION; then the size as a numeric, the name and the unique name.
pub const Union = extern struct {
    count: u16 align(1),
    props: u16 align(1),
    field_itype: TypeId align(1),
};

/// ENUM; then the name and the unique name.
pub const Enum = extern struct {
    count: u16 align(1),
    props: u16 align(1),
    base_itype: TypeId align(1),
    field_itype: TypeId align(1),
};

/// ALIAS; then the name.
pub const Alias = extern struct {
    itype: TypeId align(1),
};

/// MEMBER; then the offset as a numeric and the name.
pub const Member = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// STMEMBER; then the name.
pub const StMember = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// METHOD; then the name.
pub const Method = extern struct {
    count: u16 align(1),
    list_itype: TypeId align(1),
};

/// ONEMETHOD; then a four-byte virtual base offset for an intro or pure
/// intro method, and the name.
pub const OneMethod = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// ENUMERATE; then the value as a numeric and the name.
pub const Enumerate = extern struct {
    attribs: u16 align(1),
};

/// NESTTYPE; then the name.
pub const NestType = extern struct {
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// NESTTYPEEX; then the name.
pub const NestTypeEx = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// BCLASS; then the offset as a numeric.
pub const BClass = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// VBCLASS, IVBCLASS; then the virtual base pointer's offset and the
/// virtual table's offset as numerics.
pub const VBClass = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
    vbptr_itype: TypeId align(1),
};

/// VFUNCTAB.
pub const VFuncTab = extern struct {
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// VFUNCOFF.
pub const VFuncOff = extern struct {
    pad: u16 align(1),
    itype: TypeId align(1),
    off: u32 align(1),
};

/// FRIENDFCN; then the name.
pub const FriendFcn = extern struct {
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// FRIENDCLS.
pub const FriendCls = extern struct {
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// MEMBERMODIFY; then the name.
pub const MemberModify = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// BINTERFACE; then the offset as a numeric.
pub const BInterface = extern struct {
    attribs: u16 align(1),
    itype: TypeId align(1),
};

/// VFTABLE; then `names_len` bytes of zero-terminated names.
pub const VFTable = extern struct {
    owner_itype: TypeId align(1),
    base_table_itype: TypeId align(1),
    offset_in_object_layout: u32 align(1),
    names_len: u32 align(1),
};

/// VFTPATH; then `count` type indices.
pub const VFPath = extern struct {
    count: u32 align(1),
};

/// CLASS2, STRUCT2 (not documented; read as the reference reads it); then
/// the size as a numeric, the name and the unique name.
pub const Struct2 = extern struct {
    props: u32 align(1),
    field_itype: TypeId align(1),
    derived_itype: TypeId align(1),
    vshape_itype: TypeId align(1),
    unknown: u16 align(1),
};

/// FUNC_ID; then the name.
pub const FuncId = extern struct {
    scope_string_id: ItemId align(1),
    itype: TypeId align(1),
};

/// MFUNC_ID; then the name.
pub const MFuncId = extern struct {
    owner_itype: TypeId align(1),
    itype: TypeId align(1),
};

/// STRING_ID; then the string.
pub const StringId = extern struct {
    substr_list_id: ItemId align(1),
};

/// `CV_BuildInfoIndex`: what each item of a BUILDINFO is.
pub const BuildInfoIndex = enum(u16) {
    build_directory = 0,
    compiler_executable = 1,
    target_source_file = 2,
    combined_pdb = 3,
    compile_arguments = 4,
    _,
};

/// BUILDINFO; then `count` item ids.
pub const BuildInfo = extern struct {
    count: u16 align(1),
};

/// SUBSTR_LIST; then `count` item ids.
pub const SubstrList = extern struct {
    count: u32 align(1),
};

/// UDT_SRC_LINE.
pub const UDTSrcLine = extern struct {
    udt_itype: TypeId align(1),
    src_string_id: ItemId align(1),
    line: u32 align(1),
};

/// UDT_MOD_SRC_LINE.
pub const UDTModSrcLine = extern struct {
    udt_itype: TypeId align(1),
    src_string_id: ItemId align(1),
    line: u32 align(1),
    imod: kinds.ModIndex align(1),
};
