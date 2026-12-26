//! What the values on the stack of a DWARF expression are (DWARF 5,
//! 2.5.1): of the generic type, or of a base type the expression names.
//! In RDI's bytecode every integer stands as 64 bits, a signed one with
//! its sign, a generic one of 32 bits without, and a float as its bytes.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const eval = @import("../eval.zig");

const AT = std.dwarf.AT;
const ATE = std.dwarf.ATE;

pub const Kind = struct {
    group: Group,
    /// Its bytes; of a generic one those of an address.
    size: u8,

    /// An address-sized integer, whose sign the operation decides.
    pub fn generic(address_size: u8) Kind {
        return .{ .group = .generic, .size = address_size };
    }

    pub const Group = enum { generic, unsigned, signed, float };

    pub fn eql(a: Kind, b: Kind) bool {
        return a.group == b.group and a.size == b.size;
    }

    pub fn isFloat(k: Kind) bool {
        return k.group == .float;
    }

    /// Its type group in RDI, `generic` the one of a generic value.
    pub fn evalGroup(k: Kind, generic_group: eval.EvalTypeGroup) eval.EvalTypeGroup {
        return switch (k.group) {
            .generic => generic_group,
            .unsigned => .u,
            .signed => .s,
            .float => if (k.size == 4) .f32 else .f64,
        };
    }
};

/// The kind of the base type at `off` of `unit`, 0 being the generic one;
/// null for one there is no arithmetic of here.
pub fn kindAt(f: *const dwarf.File, unit: u32, off: u64) ?Kind {
    if (off == 0) return .generic(f.units[unit].header.encoding.addr_size);
    const r = f.target(unit, .{ .unit_ref = off }) orelse return null;
    if (f.tag(r) != std.dwarf.TAG.base_type) return null;
    const size = (f.attr(r, AT.byte_size) orelse return null).toUnsigned() orelse return null;
    if (size == 0 or size > 8) return null;
    const group: Kind.Group = switch ((f.attr(r, AT.encoding) orelse return null).toUnsigned() orelse return null) {
        ATE.signed, ATE.signed_char => .signed,
        ATE.unsigned, ATE.unsigned_char, ATE.boolean, ATE.address, ATE.UTF => .unsigned,
        ATE.float => if (size == 4 or size == 8) .float else return null,
        else => return null,
    };
    return .{ .group = group, .size = @intCast(size) };
}
