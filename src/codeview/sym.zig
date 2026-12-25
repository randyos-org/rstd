//! The fixed headers of CodeView's symbol records, each followed in the
//! record by what its comment says, and their flags. Ported from the RAD
//! Debugger's `codeview/codeview.h` ("Sym" types) at d33d0a49 (MIT; Epic
//! Games Tools). Fields are byte-aligned, as the records are packed.

const kinds = @import("kinds.zig");
const Guid = @import("../pe/format.zig").Guid;

const TypeId = kinds.TypeId;
const ItemId = kinds.ItemId;
const Reg = kinds.Reg;

/// `CV_RecHeader`: the size (of what follows it) and kind of a record.
pub const RecHeader = extern struct {
    size: u16 align(1),
    kind: u16 align(1),
};

/// `CV_ProcFlags`.
pub const ProcFlags = struct {
    pub const no_fpo: u8 = 1 << 0;
    pub const int_return: u8 = 1 << 1;
    pub const far_return: u8 = 1 << 2;
    pub const never_return: u8 = 1 << 3;
    pub const not_reached: u8 = 1 << 4;
    pub const custom_call: u8 = 1 << 5;
    pub const no_inline: u8 = 1 << 6;
    pub const opt_dbg_info: u8 = 1 << 7;
};

/// `CV_LocalFlags`.
pub const LocalFlags = struct {
    pub const param: u16 = 1 << 0;
    pub const addr_taken: u16 = 1 << 1;
    pub const compgen: u16 = 1 << 2;
    pub const aggregate: u16 = 1 << 3;
    pub const part_of_aggregate: u16 = 1 << 4;
    pub const aliased: u16 = 1 << 5;
    pub const alias: u16 = 1 << 6;
    pub const retval: u16 = 1 << 7;
    pub const opt_out: u16 = 1 << 8;
    pub const global: u16 = 1 << 9;
    pub const static: u16 = 1 << 10;
};

pub const LocalVarAttr = extern struct {
    off: u32 align(1),
    seg: u16 align(1),
    flags: u16 align(1),
};

/// COMPILE; then the version, zero-terminated. `CV_CompileFlags_Extract_*`
/// are the methods.
pub const Compile = extern struct {
    machine: u8 align(1),
    flags: u32 align(1),

    pub fn language(c: Compile) u8 {
        return @truncate(c.flags);
    }
    pub fn floatPrec(c: Compile) u2 {
        return @truncate(c.flags >> 8);
    }
    pub fn floatPkg(c: Compile) u2 {
        return @truncate(c.flags >> 10);
    }
    pub fn ambientData(c: Compile) u3 {
        return @truncate(c.flags >> 12);
    }
    pub fn ambientCode(c: Compile) u3 {
        return @truncate(c.flags >> 15);
    }
    pub fn mode(c: Compile) u1 {
        return @truncate(c.flags >> 18);
    }
};

/// SSEARCH.
pub const StartSearch = extern struct {
    start_symbol: u32 align(1),
    segment: u16 align(1),
};

/// `CV_GenericStyle`.
pub const GenericStyle = enum(u8) { void, reg, ican, icaf, iran, iraf, unused, _ };

/// `CV_GenericFlags`.
pub const GenericFlags = struct {
    pub const cstyle: u16 = 1 << 0;
    pub const rsclean: u16 = 1 << 1;
};

/// RETURN.
pub const Return = extern struct {
    flags: u16 align(1),
    style: GenericStyle align(1),
};

/// SLINK32.
pub const SLink32 = extern struct {
    frame_size: u32 align(1),
    offset: u32 align(1),
    reg: u16 align(1),
};

/// OEM.
pub const OEM = extern struct {
    id: Guid align(1),
    itype: TypeId align(1),
};

/// VFTABLE32.
pub const VPath32 = extern struct {
    root: TypeId align(1),
    path: TypeId align(1),
    off: u32 align(1),
    seg: u16 align(1),
};

/// `CV_EncodedFramePtrReg`.
pub const EncodedFramePtrReg = enum(u8) { none, stack_ptr, frame_ptr, base_ptr, _ };

/// `CV_FrameprocFlags`; bits 14 and 15 are the local base pointer, 16 and
/// 17 the parameters' (`Frameproc.localBasePointer`, `paramBasePointer`).
pub const FrameprocFlags = struct {
    pub const uses_alloca: u32 = 1 << 0;
    pub const uses_set_jmp: u32 = 1 << 1;
    pub const uses_long_jmp: u32 = 1 << 2;
    pub const uses_inl_asm: u32 = 1 << 3;
    pub const uses_eh: u32 = 1 << 4;
    pub const @"inline": u32 = 1 << 5;
    pub const has_seh: u32 = 1 << 6;
    pub const naked: u32 = 1 << 7;
    pub const has_security_checks: u32 = 1 << 8;
    pub const async_eh: u32 = 1 << 9;
    pub const gs_no_stack_ordering: u32 = 1 << 10;
    pub const was_inlined: u32 = 1 << 11;
    pub const gs_check: u32 = 1 << 12;
    pub const safe_buffers: u32 = 1 << 13;
    pub const pogo_on: u32 = 1 << 18;
    pub const pogo_counts_valid: u32 = 1 << 19;
    pub const opt_speed: u32 = 1 << 20;
    pub const has_cfg: u32 = 1 << 21;
    pub const has_cfw: u32 = 1 << 22;
};

/// FRAMEPROC.
pub const Frameproc = extern struct {
    frame_size: u32 align(1),
    pad_size: u32 align(1),
    pad_off: u32 align(1),
    save_reg_size: u32 align(1),
    eh_off: u32 align(1),
    eh_sec: u16 align(1),
    flags: u32 align(1),

    /// `CV_FrameprocFlags_Extract_LocalBasePointer`.
    pub fn localBasePointer(f: Frameproc) EncodedFramePtrReg {
        return @fromBackingInt(@as(u8, @intCast((f.flags >> 14) & 3)));
    }
    /// `CV_FrameprocFlags_Extract_ParamBasePointer`.
    pub fn paramBasePointer(f: Frameproc) EncodedFramePtrReg {
        return @fromBackingInt(@as(u8, @intCast((f.flags >> 16) & 3)));
    }
};

/// ANNOTATION; then the annotations, zero-terminated.
pub const Annotation = extern struct {
    off: u32 align(1),
    seg: u16 align(1),
    count: u16 align(1),
};

/// OBJNAME; then the name.
pub const ObjName = extern struct {
    sig: u32 align(1),
};

/// `CV_ThunkOrdinal`.
pub const ThunkOrdinal = enum(u8) { no_type, adjustor, vcall, pcode, load, tramp_incremental, tramp_branch_island, _ };

/// THUNK32; then the name and the variant.
pub const Thunk32 = extern struct {
    parent: u32 align(1),
    end: u32 align(1),
    next: u32 align(1),
    off: u32 align(1),
    sec: u16 align(1),
    len: u16 align(1),
    ord: ThunkOrdinal align(1),
};

/// BLOCK32; then the name.
pub const Block32 = extern struct {
    parent: u32 align(1),
    end: u32 align(1),
    len: u32 align(1),
    off: u32 align(1),
    sec: u16 align(1),
};

/// LABEL32; then the name.
pub const Label32 = extern struct {
    off: u32 align(1),
    sec: u16 align(1),
    flags: u8 align(1),
};

/// REGISTER; then the name.
pub const Register = extern struct {
    itype: TypeId align(1),
    reg: u16 align(1),
};

/// CONSTANT; then a numeric and the name.
pub const Constant = extern struct {
    itype: TypeId align(1),
};

/// UDT; then the name.
pub const UDT = extern struct {
    itype: TypeId align(1),
};

/// MANYREG; then `count` one-byte registers.
pub const Manyreg = extern struct {
    itype: TypeId align(1),
    count: u8 align(1),
};

/// BPREL32; then the name.
pub const BPRel32 = extern struct {
    off: u32 align(1),
    itype: TypeId align(1),
};

/// LDATA32, GDATA32; then the name.
pub const Data32 = extern struct {
    itype: TypeId align(1),
    off: u32 align(1),
    sec: u16 align(1),
};

/// `CV_Pub32Flags`.
pub const Pub32Flags = struct {
    pub const code: u32 = 1 << 0;
    pub const function: u32 = 1 << 1;
    pub const managed_code: u32 = 1 << 2;
    pub const msil: u32 = 1 << 3;
};

/// PUB32; then the name.
pub const Pub32 = extern struct {
    flags: u32 align(1),
    off: u32 align(1),
    sec: u16 align(1),
};

/// LPROC32, GPROC32 and their `_ID` and `_DPC` kinds; then the name.
pub const Proc32 = extern struct {
    parent: u32 align(1),
    end: u32 align(1),
    next: u32 align(1),
    len: u32 align(1),
    dbg_start: u32 align(1),
    dbg_end: u32 align(1),
    itype: TypeId align(1),
    off: u32 align(1),
    sec: u16 align(1),
    flags: u8 align(1),
};

/// REGREL32; then the name.
pub const Regrel32 = extern struct {
    reg_off: u32 align(1),
    itype: TypeId align(1),
    reg: Reg align(1),
};

/// LTHREAD32, GTHREAD32; then the name.
pub const Thread32 = extern struct {
    itype: TypeId align(1),
    tls_off: u32 align(1),
    tls_seg: u16 align(1),
};

/// COMPILE2; then the version, zero-terminated.
pub const Compile2 = extern struct {
    flags: u32 align(1),
    machine: kinds.Arch align(1),
    ver_fe_major: u16 align(1),
    ver_fe_minor: u16 align(1),
    ver_fe_build: u16 align(1),
    ver_major: u16 align(1),
    ver_minor: u16 align(1),
    ver_build: u16 align(1),

    /// `CV_Compile2Flags_Extract_Language`.
    pub fn language(c: Compile2) kinds.Language {
        return @fromBackingInt(@as(u16, @as(u8, @truncate(c.flags))));
    }
};

/// MANYREG2; then `count` two-byte registers.
pub const Manyreg2 = extern struct {
    itype: TypeId align(1),
    count: u16 align(1),
};

/// LOCALSLOT; then the name.
pub const Slot = extern struct {
    slot_index: u32 align(1),
    itype: TypeId align(1),
};

/// MANFRAMEREL, ATTR_FRAMEREL; then the name.
pub const AttrFrameRel = extern struct {
    off: u32 align(1),
    itype: TypeId align(1),
    attr: LocalVarAttr align(1),
};

/// MANREGISTER, ATTR_REGISTER; then the name.
pub const AttrReg = extern struct {
    itype: TypeId align(1),
    attr: LocalVarAttr align(1),
    reg: u16 align(1),
};

/// MANMANYREG, ATTR_MANYREG; then `count` one-byte registers and the name.
pub const AttrManyReg = extern struct {
    itype: TypeId align(1),
    attr: LocalVarAttr align(1),
    count: u8 align(1),
};

/// MANREGREL, ATTR_REGREL; then the name.
pub const AttrRegRel = extern struct {
    off: u32 align(1),
    itype: TypeId align(1),
    reg: u16 align(1),
    attr: LocalVarAttr align(1),
};

/// UNAMESPACE: `dummy` is the name's first byte; the fixed part is empty.
pub const UNamespace = extern struct {
    dummy: u8 align(1),
};

/// PROCREF, DATAREF, LPROCREF; then the name.
pub const Ref2 = extern struct {
    suc_name: u32 align(1),
    sym_off: u32 align(1),
    imod: kinds.ModIndex align(1),
};

/// `CV_TrampolineKind`.
pub const TrampolineKind = enum(u16) { incremental, branch_island, _ };

/// TRAMPOLINE.
pub const Trampoline = extern struct {
    kind: TrampolineKind align(1),
    thunk_size: u16 align(1),
    thunk_sec_off: u32 align(1),
    target_sec_off: u32 align(1),
    thunk_sec: u16 align(1),
    target_sec: u16 align(1),
};

/// `CV_SepcodeFlags`.
pub const SepcodeFlags = struct {
    pub const is_lexical_scope: u32 = 1 << 0;
    pub const returns_to_parent: u32 = 1 << 1;
};

/// SEPCODE.
pub const Sepcode = extern struct {
    parent: u32 align(1),
    end: u32 align(1),
    len: u32 align(1),
    flags: u32 align(1),
    sec_off: u32 align(1),
    sec_parent_off: u32 align(1),
    sec: u16 align(1),
    sec_parent: u16 align(1),
};

/// SECTION; then the name.
pub const Section = extern struct {
    sec_index: u16 align(1),
    @"align": u8 align(1),
    pad: u8 align(1),
    rva: u32 align(1),
    size: u32 align(1),
    characteristics: u32 align(1),
};

/// COFFGROUP; then the name.
pub const CoffGroup = extern struct {
    size: u32 align(1),
    characteristics: u32 align(1),
    off: u32 align(1),
    sec: u16 align(1),
};

/// `CV_ExportFlags`.
pub const ExportFlags = struct {
    pub const constant: u16 = 1 << 0;
    pub const data: u16 = 1 << 1;
    pub const private: u16 = 1 << 2;
    pub const no_name: u16 = 1 << 3;
    pub const ordinal: u16 = 1 << 4;
    pub const forwarder: u16 = 1 << 5;
};

/// EXPORT; then the name.
pub const Export = extern struct {
    ordinal: u16 align(1),
    flags: u16 align(1),
};

/// CALLSITEINFO.
pub const CallSiteInfo = extern struct {
    off: u32 align(1),
    sec: u16 align(1),
    pad: u16 align(1),
    itype: TypeId align(1),
};

/// `CV_FrameCookieKind`.
pub const FrameCookieKind = enum(u8) { copy, xor_sp, xor_bp, xor_r13, _ };

/// FRAMECOOKIE.
pub const FrameCookie = extern struct {
    off: u32 align(1),
    reg: Reg align(1),
    kind: FrameCookieKind align(1),
    flags: u8 align(1),
};

/// `CV_DiscardedKind`.
pub const DiscardedKind = enum(u8) { unknown, not_selected, not_referenced, _ };

/// DISCARDED; then the data.
pub const Discarded = extern struct {
    kind: DiscardedKind align(1),
    file_id: u32 align(1),
    file_ln: u32 align(1),
};

/// `CV_Compile3Flags`; the low byte is the language.
pub const Compile3Flags = struct {
    pub const ec: u32 = 1 << 8;
    pub const no_dbg_info: u32 = 1 << 9;
    pub const ltcg: u32 = 1 << 10;
    pub const no_data_align: u32 = 1 << 11;
    pub const managed_present: u32 = 1 << 12;
    pub const security_checks: u32 = 1 << 13;
    pub const hot_patch: u32 = 1 << 14;
    pub const cvtcil: u32 = 1 << 15;
    pub const msil_module: u32 = 1 << 16;
    pub const sdl: u32 = 1 << 17;
    pub const pgo: u32 = 1 << 18;
    pub const exp: u32 = 1 << 19;
};

/// COMPILE3; then the version, zero-terminated.
pub const Compile3 = extern struct {
    flags: u32 align(1),
    machine: kinds.Arch align(1),
    ver_fe_major: u16 align(1),
    ver_fe_minor: u16 align(1),
    ver_fe_build: u16 align(1),
    ver_feqfe: u16 align(1),
    ver_major: u16 align(1),
    ver_minor: u16 align(1),
    ver_build: u16 align(1),
    ver_qfe: u16 align(1),

    /// `CV_Compile3Flags_Extract_Language`.
    pub fn language(c: Compile3) kinds.Language {
        return @fromBackingInt(@as(u16, @as(u8, @truncate(c.flags))));
    }
};

/// ENVBLOCK; then zero-terminated strings.
pub const EnvBlock = extern struct {
    flags: u8 align(1),
};

/// LOCAL; then the name.
pub const Local = extern struct {
    itype: TypeId align(1),
    flags: u16 align(1),
};

/// `CV_LvarAddrRange`.
pub const LvarAddrRange = extern struct {
    off: u32 align(1),
    sec: u16 align(1),
    len: u16 align(1),
};

/// `CV_LvarAddrGap`; the gaps fill the rest of a DEFRANGE record.
pub const LvarAddrGap = extern struct {
    off: u16 align(1),
    len: u16 align(1),
};

/// `CV_RangeAttribs`.
pub const RangeAttribs = struct {
    pub const maybe: u16 = 1 << 0;
};

/// DEFRANGE.
pub const Defrange = extern struct {
    program: u32 align(1),
    range: LvarAddrRange align(1),
};

/// DEFRANGE_SUBFIELD.
pub const DefrangeSubfield = extern struct {
    program: u32 align(1),
    off_in_parent: u32 align(1),
    range: LvarAddrRange align(1),
};

/// DEFRANGE_REGISTER.
pub const DefrangeRegister = extern struct {
    reg: Reg align(1),
    attribs: u16 align(1),
    range: LvarAddrRange align(1),
};

/// DEFRANGE_FRAMEPOINTER_REL.
pub const DefrangeFramepointerRel = extern struct {
    off: i32 align(1),
    range: LvarAddrRange align(1),
};

/// DEFRANGE_SUBFIELD_REGISTER.
pub const DefrangeSubfieldRegister = extern struct {
    reg: Reg align(1),
    attribs: u16 align(1),
    field_offset: u32 align(1),
    range: LvarAddrRange align(1),

    /// `CV_DefrangeSubfieldRegister_Extract_ParentOffset`.
    pub fn parentOffset(d: DefrangeSubfieldRegister) u32 {
        return d.field_offset & 0x1fff;
    }
};

/// DEFRANGE_FRAMEPOINTER_REL_FULL_SCOPE.
pub const DefrangeFramepointerRelFullScope = extern struct {
    off: i32 align(1),
};

/// `CV_DefrangeRegisterRelFlags`.
pub const DefrangeRegisterRelFlags = struct {
    pub const spilled_out_udt_member: u16 = 1 << 0;
};

/// DEFRANGE_REGISTER_REL.
pub const DefrangeRegisterRel = extern struct {
    reg: Reg align(1),
    flags: u16 align(1),
    reg_off: i32 align(1),
    range: LvarAddrRange align(1),

    /// `CV_DefrangeRegisterRelFlag_Extract_OffsetParent`.
    pub fn offsetParent(d: DefrangeRegisterRel) u16 {
        return (d.flags >> 4) & 0xfff;
    }
};

/// DEFRANGE_REGISTER_REL_INDIR, LLVM 23's (`DefRangeRegisterRelIndirHeader`
/// in its `SymbolRecord.h`): at `*(reg + reg_off) + udt_off`.
pub const DefrangeRegisterRelIndir = extern struct {
    reg: Reg align(1),
    /// As in `DefrangeRegisterRel`.
    flags: u16 align(1),
    reg_off: i32 align(1),
    udt_off: i32 align(1),
    range: LvarAddrRange align(1),

    pub fn offsetParent(d: DefrangeRegisterRelIndir) u16 {
        return (d.flags >> 4) & 0xfff;
    }
};

/// BUILDINFO.
pub const BuildInfo = extern struct {
    id: ItemId align(1),
};

/// `CV_InlineBinaryAnnotation`.
pub const InlineBinaryAnnotation = enum(u32) {
    null,
    code_offset,
    change_code_offset_base,
    change_code_offset,
    change_code_length,
    change_file,
    change_line_offset,
    change_line_end_delta,
    change_range_kind,
    change_column_start,
    change_column_end_delta,
    change_code_offset_and_line_offset,
    change_code_length_and_code_offset,
    change_column_end,
    _,
};

/// `CV_InlineRangeKind`.
pub const InlineRangeKind = enum(u32) { expr, stmt, _ };

/// INLINESITE; then the binary annotations.
pub const InlineSite = extern struct {
    parent: u32 align(1),
    end: u32 align(1),
    inlinee: ItemId align(1),
};

/// INLINESITE2; then the binary annotations.
pub const InlineSite2 = extern struct {
    parent_off: u32 align(1),
    end_off: u32 align(1),
    inlinee: ItemId align(1),
    invocations: u32 align(1),
};

/// FILESTATIC; then the name.
pub const FileStatic = extern struct {
    itype: TypeId align(1),
    mod_offset: u32 align(1),
    flags: u16 align(1),
};

/// `CV_ArmSwitchKind`.
pub const ArmSwitchKind = enum(u16) { int1, uint1, int2, uint2, int4, uint5, pointer, uint1shl1, uint2shl1, int1sshl1, int2sshl1, _ };

/// ARMSWITCHTABLE.
pub const ArmSwitchTable = extern struct {
    off_base: u32 align(1),
    sec_base: u16 align(1),
    kind: ArmSwitchKind align(1),
    off_branch: u32 align(1),
    off_table: u32 align(1),
    sec_branch: u16 align(1),
    sec_table: u16 align(1),
    entry_count: u32 align(1),
};

/// CALLEES, CALLERS; then `count` type ids and as many invocation counts
/// as fit.
pub const FunctionList = extern struct {
    count: u32 align(1),
};

/// POGODATA.
pub const PogoInfo = extern struct {
    invocations: u32 align(1),
    dynamic_inst_count: u64 align(1),
    static_inst_count: u32 align(1),
    post_inline_static_inst_count: u32 align(1),
};

/// HEAPALLOCSITE.
pub const HeapAllocSite = extern struct {
    off: u32 align(1),
    sec: u16 align(1),
    call_inst_len: u16 align(1),
    itype: TypeId align(1),
};

/// `CV_ModTypeRefFlags`.
pub const ModTypeRefFlags = struct {
    pub const none: u32 = 1 << 0;
    pub const ref_tmpct: u32 = 1 << 1;
    pub const own_tmpct: u32 = 1 << 2;
    pub const own_tmr: u32 = 1 << 3;
    pub const own_tm: u32 = 1 << 4;
    pub const ref_tm: u32 = 1 << 5;
};

/// MOD_TYPEREF; the words hold a stream number or a module index,
/// depending on the flags (undocumented).
pub const ModTypeRef = extern struct {
    flags: u32 align(1),
    word0: u32 align(1),
    word1: u32 align(1),
};

/// `CV_RefMiniPdbFlags`.
pub const RefMiniPdbFlags = struct {
    pub const local: u16 = 1 << 0;
    pub const data: u16 = 1 << 1;
    pub const udt: u16 = 1 << 2;
    pub const label: u16 = 1 << 3;
    pub const @"const": u16 = 1 << 4;
};

/// REF_MINIPDB; then the name.
pub const RefMiniPdb = extern struct {
    data: u32 align(1),
    imod: kinds.ModIndex align(1),
    flags: u16 align(1),
};

/// `CV_FastLinkFlags`.
pub const FastLinkFlags = struct {
    pub const is_global_data: u16 = 1 << 0;
    pub const is_data: u16 = 1 << 1;
    pub const is_udt: u16 = 1 << 2;
    pub const is_const: u16 = 1 << 4;
    pub const is_namespace: u16 = 1 << 6;
};

/// FASTLINK; then the name.
pub const FastLink = extern struct {
    itype: TypeId align(1),
    flags: u16 align(1),
};

/// INLINEES; then `count` words.
pub const Inlinees = extern struct {
    count: u32 align(1),
};
