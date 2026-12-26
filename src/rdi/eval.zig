//! RDI's location bytecode: its operations and how many bytes, pops and
//! pushes each takes, the type groups and their conversions. Ported from
//! the RAD Debugger's `rdi/rdi.mdesk` (`RDI_EvalOpTable`,
//! `RDI_EvalTypeGroupTable`, `RDI_EvalConversionKindTable`) and the
//! functions `lib_rdi/rdi.c` has on them, at d33d0a49 (MIT; Epic Games
//! Tools).

/// `RDI_EvalOp`.
pub const EvalOp = enum(u8) {
    stop = 0,
    noop = 1,
    cond = 2,
    skip = 3,
    mem_read = 4,
    reg_read = 5,
    frame_off = 6,
    module_off = 7,
    tls_off = 8,
    object_off = 9,
    cfa = 10,
    const_u8 = 11,
    const_u16 = 12,
    const_u32 = 13,
    const_u64 = 14,
    const_u128 = 15,
    const_u256 = 16,
    const_u512 = 17,
    const_string = 18,
    abs = 19,
    neg = 20,
    add = 21,
    sub = 22,
    mul = 23,
    div = 24,
    mod = 25,
    lshift = 26,
    rshift = 27,
    bit_and = 28,
    bit_or = 29,
    bit_xor = 30,
    bit_not = 31,
    log_and = 32,
    log_or = 33,
    log_not = 34,
    eq_eq = 35,
    nt_eq = 36,
    ls_eq = 37,
    gr_eq = 38,
    less = 39,
    grtr = 40,
    trunc = 41,
    trunc_signed = 42,
    convert = 43,
    pick = 44,
    pop = 45,
    value_read = 46,
    byte_swap = 47,
    call_site_value = 48,
    partial_value = 49,
    partial_value_bit = 50,
    swap = 51,
    push_cfa = 52,
    _,

    pub const count = 53;
    pub const first_logical: EvalOp = .log_and;
    pub const last_logical: EvalOp = .grtr;

    /// Its row of `RDI_EvalOpTable`; the `COUNT` row (all zero) past the
    /// known operations.
    pub fn info(op: EvalOp) OpInfo {
        const i = @backingInt(op);
        return if (i < count) op_table[i] else .{ .name = "", .decodes = 0, .pops = 0, .pushes = 0 };
    }

    /// `rdi_eval_op_ctrlbits_table[op]` (`RDI_EVAL_CTRLBITS`).
    pub fn ctrlBits(op: EvalOp) u16 {
        const r = op.info();
        return (@as(u16, r.decodes) << 8) | (@as(u16, r.pops) << 4) | r.pushes;
    }

    /// `rdi_eval_op_typegroup_are_compatible`.
    pub fn typeGroupCompatible(op: EvalOp, group: EvalTypeGroup) bool {
        return switch (op) {
            .neg, .add, .sub, .mul, .div, .eq_eq, .nt_eq, .ls_eq, .gr_eq, .less, .grtr => group != .other,
            .mod, .lshift, .rshift, .bit_not, .bit_and, .bit_xor, .bit_or, .log_not, .log_and, .log_or => group == .s or group == .u,
            else => false,
        };
    }
};

/// A row of `RDI_EvalOpTable`: the X-list name, the immediate's size in
/// bytes, and the stack values taken and left.
pub const OpInfo = struct {
    name: []const u8,
    decodes: u8,
    pops: u4,
    pushes: u4,
};

const op_table = [EvalOp.count]OpInfo{
    .{ .name = "Stop", .decodes = 0, .pops = 0, .pushes = 0 },
    .{ .name = "Noop", .decodes = 0, .pops = 0, .pushes = 0 },
    .{ .name = "Cond", .decodes = 2, .pops = 1, .pushes = 0 },
    .{ .name = "Skip", .decodes = 2, .pops = 0, .pushes = 0 },
    .{ .name = "MemRead", .decodes = 1, .pops = 1, .pushes = 1 },
    .{ .name = "RegRead", .decodes = 4, .pops = 0, .pushes = 1 },
    .{ .name = "FrameOff", .decodes = 8, .pops = 0, .pushes = 1 },
    .{ .name = "ModuleOff", .decodes = 4, .pops = 0, .pushes = 1 },
    .{ .name = "TLSOff", .decodes = 4, .pops = 0, .pushes = 1 },
    .{ .name = "ObjectOff", .decodes = 0, .pops = 0, .pushes = 0 },
    .{ .name = "CFA", .decodes = 0, .pops = 0, .pushes = 0 },
    .{ .name = "ConstU8", .decodes = 1, .pops = 0, .pushes = 1 },
    .{ .name = "ConstU16", .decodes = 2, .pops = 0, .pushes = 1 },
    .{ .name = "ConstU32", .decodes = 4, .pops = 0, .pushes = 1 },
    .{ .name = "ConstU64", .decodes = 8, .pops = 0, .pushes = 1 },
    .{ .name = "ConstU128", .decodes = 16, .pops = 0, .pushes = 1 },
    .{ .name = "ConstU256", .decodes = 32, .pops = 0, .pushes = 1 },
    .{ .name = "ConstU512", .decodes = 64, .pops = 0, .pushes = 1 },
    .{ .name = "ConstString", .decodes = 8, .pops = 0, .pushes = 1 },
    .{ .name = "Abs", .decodes = 2, .pops = 1, .pushes = 1 },
    .{ .name = "Neg", .decodes = 2, .pops = 1, .pushes = 1 },
    .{ .name = "Add", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Sub", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Mul", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Div", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Mod", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "LShift", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "RShift", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "BitAnd", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "BitOr", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "BitXor", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "BitNot", .decodes = 2, .pops = 1, .pushes = 1 },
    .{ .name = "LogAnd", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "LogOr", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "LogNot", .decodes = 2, .pops = 1, .pushes = 1 },
    .{ .name = "EqEq", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "NtEq", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "LsEq", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "GrEq", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Less", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Grtr", .decodes = 2, .pops = 2, .pushes = 1 },
    .{ .name = "Trunc", .decodes = 1, .pops = 1, .pushes = 1 },
    .{ .name = "TruncSigned", .decodes = 1, .pops = 1, .pushes = 1 },
    .{ .name = "Convert", .decodes = 2, .pops = 1, .pushes = 1 },
    .{ .name = "Pick", .decodes = 1, .pops = 0, .pushes = 1 },
    .{ .name = "Pop", .decodes = 0, .pops = 1, .pushes = 0 },
    .{ .name = "ValueRead", .decodes = 1, .pops = 2, .pushes = 1 },
    .{ .name = "ByteSwap", .decodes = 1, .pops = 1, .pushes = 1 },
    .{ .name = "CallSiteValue", .decodes = 4, .pops = 0, .pushes = 0 },
    .{ .name = "PartialValue", .decodes = 4, .pops = 0, .pushes = 0 },
    .{ .name = "PartialValueBit", .decodes = 8, .pops = 0, .pushes = 0 },
    .{ .name = "Swap", .decodes = 0, .pops = 2, .pushes = 2 },
    .{ .name = "PushCfa", .decodes = 0, .pops = 0, .pushes = 1 },
};

/// `RDI_EvalTypeGroup`.
pub const EvalTypeGroup = enum(u8) {
    other = 0,
    u = 1,
    s = 2,
    f32 = 3,
    f64 = 4,
    f80 = 5,
    f128 = 6,
    _,

    pub const count = 7;

    /// The X-list's name ("F32"); null for an unknown group.
    pub fn name(g: EvalTypeGroup) ?[]const u8 {
        return switch (g) {
            .other => "Other",
            .u => "U",
            .s => "S",
            .f32 => "F32",
            .f64 => "F64",
            .f80 => "F80",
            .f128 => "F128",
            _ => null,
        };
    }
};

/// `RDI_EvalConversionKind`.
pub const EvalConversionKind = enum(u8) {
    noop = 0,
    legal = 1,
    other_to_other = 2,
    to_other = 3,
    from_other = 4,
    _,

    pub const count = 5;

    /// The message for a conversion that cannot be made, empty for one
    /// that can. `rdi_explanation_string_from_eval_conversion_kind`, whose
    /// size counts the string's terminating zero; this one has no zero.
    pub fn explanation(k: EvalConversionKind) []const u8 {
        return switch (k) {
            .other_to_other => "Cannot convert between these types.",
            .to_other => "Cannot convert to this type.",
            .from_other => "Cannot convert this type.",
            else => "",
        };
    }
};

/// `rdi_eval_conversion_kind_from_typegroups`, from the mdesk's square
/// matrix (row: from, column: to; the `COUNT` row is all `noop`). The
/// metagen writes only the first five columns into `rdi.c`, so the
/// reference's own table has `noop` where this one says what the mdesk
/// does for conversions to `f80` and `f128`.
pub fn conversionKind(in: EvalTypeGroup, out: EvalTypeGroup) EvalConversionKind {
    const i = @backingInt(in);
    const o = @backingInt(out);
    if (i > EvalTypeGroup.count or o >= EvalTypeGroup.count) return .noop;
    return conversion_matrix[i][o];
}

const conversion_matrix = blk: {
    const N: EvalConversionKind = .noop;
    const L: EvalConversionKind = .legal;
    const OO: EvalConversionKind = .other_to_other;
    const TO: EvalConversionKind = .to_other;
    const FO: EvalConversionKind = .from_other;
    break :blk [EvalTypeGroup.count + 1][EvalTypeGroup.count]EvalConversionKind{
        .{ OO, FO, FO, FO, FO, FO, FO },
        .{ TO, N, N, L, L, L, L },
        .{ TO, N, N, L, L, L, L },
        .{ TO, L, L, N, L, L, L },
        .{ TO, L, L, L, N, L, L },
        .{ TO, L, L, L, L, N, L },
        .{ TO, L, L, L, L, L, N },
        .{ N, N, N, N, N, N, N },
    };
};

/// `RDI_EncodeRegReadParam`: the `reg_read` immediate.
pub fn encodeRegReadParam(reg: u8, byte_size: u8, byte_pos: u8) u32 {
    return @as(u32, reg) | (@as(u32, byte_size) << 8) | (@as(u32, byte_pos) << 16);
}

/// The offset of a `partial_value_bit` whose piece is not known, after a 0
/// that stands for it: rstd's own, which a reader that does not know it
/// finds to be no piece of a value.
pub const unknown_piece: u32 = 0xffffffff;

/// Marks what a location's bytecode computes as a guess: rstd's own, which
/// does nothing for a reader that does not know it.
pub const guess: EvalOp = .noop;

/// The bytes a location's bytecode takes in `stream`, up to its `stop`.
/// `rdi_size_from_bytecode_stream` (`lib_rdi/rdi_parse.c`), which counts
/// from the byte after the location kind that starts `stream`.
pub fn sizeFromBytecodeStream(stream: []const u8) u64 {
    var size: u64 = 0;
    var off: usize = 1;
    while (off < stream.len) {
        const op: EvalOp = @fromBackingInt(stream[off]);
        if (op == .stop) break;
        const p_size = op.info().decodes;
        size += 1 + p_size;
        off += 1 + p_size;
    }
    return size;
}
