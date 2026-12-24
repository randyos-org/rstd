//! Attribute values by form (DWARF 5, 7.5.6): what a form says a value is,
//! before a unit's bases resolve it.

const std = @import("std");
const cursor = @import("cursor.zig");

const FORM = std.dwarf.FORM;
const Cursor = cursor.Cursor;

/// What decides the size of an encoded value, from a unit's header.
pub const Encoding = struct {
    version: u16,
    format: std.dwarf.Format,
    addr_size: u8,

    pub fn offsetSize(e: Encoding) u8 {
        return switch (e.format) {
            .@"32" => 4,
            .@"64" => 8,
        };
    }
};

pub const Value = union(enum) {
    address: u64,
    /// An index into `.debug_addr`.
    address_index: u64,
    /// `data1` to `data8` and `udata`, or a section offset before DWARF 4;
    /// `size` is the bytes a sized form has, 0 for `udata`.
    unsigned: struct { value: u64, size: u8 },
    signed: i64,
    data16: [16]u8,
    block: []const u8,
    expression: []const u8,
    flag: bool,
    string: []const u8,
    /// Offsets into `.debug_str` and `.debug_line_str`.
    string_offset: u64,
    line_string_offset: u64,
    /// An index into the unit's `.debug_str_offsets`.
    string_index: u64,
    /// An entry's offset from the start of its unit.
    unit_ref: u64,
    /// An entry's offset in `.debug_info`.
    info_ref: u64,
    /// A type unit's signature.
    type_signature: u64,
    section_offset: u64,
    location_list_index: u64,
    range_list_index: u64,
    /// A reference into another file, which this does not read.
    other_file: u64,

    /// The value as an unsigned number, null for a form that is not one.
    pub fn toUnsigned(v: Value) ?u64 {
        return switch (v) {
            .unsigned => |u| u.value,
            .signed => |s| @bitCast(s),
            .section_offset => |o| o,
            .flag => |f| @intFromBool(f),
            else => null,
        };
    }

    /// The value as a signed number: a sized form's top bit is its sign,
    /// as GCC writes a negative one.
    pub fn toSigned(v: Value) ?i64 {
        return switch (v) {
            .unsigned => |u| switch (u.size) {
                1 => @as(i8, @bitCast(@as(u8, @truncate(u.value)))),
                2 => @as(i16, @bitCast(@as(u16, @truncate(u.value)))),
                4 => @as(i32, @bitCast(@as(u32, @truncate(u.value)))),
                else => @bitCast(u.value),
            },
            .signed => |s| s,
            else => null,
        };
    }

    /// The value as an offset into another section: `sec_offset`, or
    /// `data4` and `data8` before DWARF 4.
    pub fn toOffset(v: Value) ?u64 {
        return switch (v) {
            .section_offset => |o| o,
            .unsigned => |u| if (u.size >= 4) u.value else null,
            else => null,
        };
    }
};

pub const Error = cursor.Error || error{
    /// A form this does not know, whose size is thus unknown.
    UnknownForm,
};

/// The value of `form` at `c`; `implicit` is the abbreviation's own value,
/// for `implicit_const`.
pub fn read(c: *Cursor, form: u64, implicit: i64, enc: Encoding) Error!Value {
    return switch (form) {
        FORM.addr => .{ .address = try c.sized(enc.addr_size) },
        FORM.addrx, FORM.GNU_addr_index => .{ .address_index = try c.uleb() },
        FORM.addrx1 => .{ .address_index = try c.sized(1) },
        FORM.addrx2 => .{ .address_index = try c.sized(2) },
        FORM.addrx3 => .{ .address_index = try c.sized(3) },
        FORM.addrx4 => .{ .address_index = try c.sized(4) },
        FORM.block1 => .{ .block = try c.bytes(try c.sized(1)) },
        FORM.block2 => .{ .block = try c.bytes(try c.sized(2)) },
        FORM.block4 => .{ .block = try c.bytes(try c.sized(4)) },
        FORM.block => .{ .block = try c.bytes(try c.uleb()) },
        FORM.exprloc => .{ .expression = try c.bytes(try c.uleb()) },
        FORM.data1 => .{ .unsigned = .{ .value = try c.sized(1), .size = 1 } },
        FORM.data2 => .{ .unsigned = .{ .value = try c.sized(2), .size = 2 } },
        FORM.data4 => .{ .unsigned = .{ .value = try c.sized(4), .size = 4 } },
        FORM.data8 => .{ .unsigned = .{ .value = try c.sized(8), .size = 8 } },
        FORM.data16 => .{ .data16 = (try c.bytes(16))[0..16].* },
        FORM.udata => .{ .unsigned = .{ .value = try c.uleb(), .size = 0 } },
        FORM.sdata => .{ .signed = try c.sleb() },
        FORM.implicit_const => .{ .signed = implicit },
        FORM.flag => .{ .flag = try c.sized(1) != 0 },
        FORM.flag_present => .{ .flag = true },
        FORM.string => .{ .string = try c.cstr() },
        FORM.strp => .{ .string_offset = try c.sized(enc.offsetSize()) },
        FORM.line_strp => .{ .line_string_offset = try c.sized(enc.offsetSize()) },
        FORM.strx, FORM.GNU_str_index => .{ .string_index = try c.uleb() },
        FORM.strx1 => .{ .string_index = try c.sized(1) },
        FORM.strx2 => .{ .string_index = try c.sized(2) },
        FORM.strx3 => .{ .string_index = try c.sized(3) },
        FORM.strx4 => .{ .string_index = try c.sized(4) },
        FORM.ref1 => .{ .unit_ref = try c.sized(1) },
        FORM.ref2 => .{ .unit_ref = try c.sized(2) },
        FORM.ref4 => .{ .unit_ref = try c.sized(4) },
        FORM.ref8 => .{ .unit_ref = try c.sized(8) },
        FORM.ref_udata => .{ .unit_ref = try c.uleb() },
        // an address's size in DWARF 2, an offset's since
        FORM.ref_addr => .{ .info_ref = try c.sized(if (enc.version <= 2) enc.addr_size else enc.offsetSize()) },
        FORM.ref_sig8 => .{ .type_signature = try c.sized(8) },
        FORM.sec_offset => .{ .section_offset = try c.sized(enc.offsetSize()) },
        FORM.loclistx => .{ .location_list_index = try c.uleb() },
        FORM.rnglistx => .{ .range_list_index = try c.uleb() },
        FORM.ref_sup4 => .{ .other_file = try c.sized(4) },
        FORM.ref_sup8 => .{ .other_file = try c.sized(8) },
        FORM.strp_sup, FORM.GNU_ref_alt, FORM.GNU_strp_alt => .{ .other_file = try c.sized(enc.offsetSize()) },
        // the form is in the entry; an indirect one of itself is refused
        FORM.indirect => {
            const actual = try c.uleb();
            if (actual == FORM.indirect or actual == FORM.implicit_const) return error.UnknownForm;
            return read(c, actual, 0, enc);
        },
        else => error.UnknownForm,
    };
}
