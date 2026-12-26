//! `RDI_Location`: a symbol's location packed into 64 bits, a kind in the
//! top byte and per-kind fields below. Ported from the RAD Debugger's
//! `lib_rdi/rdi.h` (`RDI_Location_*` and the `rdi_*_from_location` and
//! `rdi_location_*` macros) at d33d0a49 (MIT; Epic Games Tools).

/// `RDI_LocationKind`.
pub const LocationKind = enum(u8) {
    null = 0x0,
    addr_bytecode_stream = 0x1,
    val_bytecode_stream = 0x2,
    addr_reg_plus_off = 0x3,
    addr_addr_reg_plus_off = 0x4,
    val_reg = 0x5,
    module_off = 0x6,
    tls_off = 0x7,
    constant_data_off = 0x8,
    set = 0x9,
    _,

    /// The X-list's name ("AddrRegPlusOff"); null for an unknown kind.
    pub fn name(k: LocationKind) ?[]const u8 {
        return switch (k) {
            .null => "NULL",
            .addr_bytecode_stream => "AddrBytecodeStream",
            .val_bytecode_stream => "ValBytecodeStream",
            .addr_reg_plus_off => "AddrRegPlusOff",
            .addr_addr_reg_plus_off => "AddrAddrRegPlusOff",
            .val_reg => "ValReg",
            .module_off => "ModuleOff",
            .tls_off => "TLSOff",
            .constant_data_off => "ConstantDataOff",
            .set => "Set",
            _ => null,
        };
    }
};

pub const Location = u64;

pub const kind_mask: u64 = 0xff00000000000000;
pub const kind_shift = 56;
pub const off_mask: u64 = 0x00ffffffffffffff;
pub const off_shift = 0;
pub const set_first_index_mask: u64 = 0x00000000ffffffff;
pub const set_first_index_shift = 0;
pub const set_count_mask: u64 = 0x00ffffff00000000;
pub const set_count_shift = 32;
pub const reg_code_mask: u64 = 0x00ff000000000000;
pub const reg_code_shift = 48;
pub const reg_off_mask: u64 = 0x0000ffff00000000;
pub const reg_off_shift = 32;

/// `rdi_kind_from_location`.
pub fn kind(l: Location) LocationKind {
    return @fromBackingInt(@as(u8, @intCast((l & kind_mask) >> kind_shift)));
}

/// `rdi_regcode_from_location`.
pub fn regCode(l: Location) u8 {
    return switch (kind(l)) {
        .addr_reg_plus_off, .addr_addr_reg_plus_off, .val_reg => @intCast((l & reg_code_mask) >> reg_code_shift),
        else => 0,
    };
}

/// `rdi_regoff_from_location`: a signed 16-bit offset.
pub fn regOff(l: Location) i64 {
    return switch (kind(l)) {
        .addr_reg_plus_off, .addr_addr_reg_plus_off => @as(i16, @bitCast(@as(u16, @intCast((l & reg_off_mask) >> reg_off_shift)))),
        else => 0,
    };
}

fn offIf(l: Location, k: LocationKind) u64 {
    return if (kind(l) == k) (l & off_mask) >> off_shift else 0;
}

/// `rdi_voff_from_location`.
pub fn voff(l: Location) u64 {
    return offIf(l, .module_off);
}

/// `rdi_toff_from_location`.
pub fn toff(l: Location) u64 {
    return offIf(l, .tls_off);
}

/// `rdi_constant_data_off_from_location`.
pub fn constantDataOff(l: Location) u64 {
    return offIf(l, .constant_data_off);
}

/// `rdi_bytecode_data_off_from_location`.
pub fn bytecodeDataOff(l: Location) u64 {
    return switch (kind(l)) {
        .addr_bytecode_stream, .val_bytecode_stream => (l & off_mask) >> off_shift,
        else => 0,
    };
}

/// `rdi_set_first_index_from_location`.
pub fn setFirstIndex(l: Location) u64 {
    return if (kind(l) == .set) (l & set_first_index_mask) >> set_first_index_shift else 0;
}

/// `rdi_set_count_from_location`.
pub fn setCount(l: Location) u64 {
    return if (kind(l) == .set) (l & set_count_mask) >> set_count_shift else 0;
}

fn kindBits(k: LocationKind) u64 {
    return (@as(u64, @backingInt(k)) << kind_shift) & kind_mask;
}

/// `rdi_location_voff`.
pub fn fromVoff(v: u64) Location {
    return kindBits(.module_off) | (v & ~kind_mask);
}

/// `rdi_location_toff`.
pub fn fromToff(t: u64) Location {
    return kindBits(.tls_off) | (t & ~kind_mask);
}

/// `rdi_location_constant_data_off`.
pub fn fromConstantDataOff(off: u64) Location {
    return kindBits(.constant_data_off) | (off & ~kind_mask);
}

/// `rdi_location_reg`; `off` is truncated to its low 16 bits.
pub fn fromReg(k: LocationKind, reg: u8, off: i64) Location {
    const off_bits: u64 = @as(u16, @truncate(@as(u64, @bitCast(off))));
    return kindBits(k) | ((@as(u64, reg) << reg_code_shift) & reg_code_mask) | ((off_bits << reg_off_shift) & reg_off_mask);
}

/// `rdi_location_bytecode`.
pub fn fromBytecode(k: LocationKind, off: u64) Location {
    return kindBits(k) | ((off << off_shift) & off_mask);
}

/// A set of `count` elements from `first` in the set elements' section;
/// the reference writes these fields by hand where it bakes locations.
pub fn fromSet(first: u32, count: u32) Location {
    return kindBits(.set) | ((@as(u64, count) << set_count_shift) & set_count_mask) | ((@as(u64, first) << set_first_index_shift) & set_first_index_mask);
}
