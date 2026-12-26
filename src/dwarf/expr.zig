//! The operations of location expressions with their operands (DWARF 5,
//! 2.5 and 7.7.1, and GCC's own ones). What they compute is the reader's.

const std = @import("std");
const cursor = @import("cursor.zig");
const form = @import("form.zig");

const OP = std.dwarf.OP;
const Cursor = cursor.Cursor;

/// GCC's reference to a variable whose value is meant, which `std.dwarf`
/// lacks.
pub const gnu_variable_value = 0xfd;

pub const Error = cursor.Error || error{
    /// An operation this does not know, whose operands are thus unknown.
    UnknownOperation,
};

/// An operation; an operand it does not have is 0 or empty.
pub const Op = struct {
    code: u8,
    /// Its offset in the expression.
    off: u64,
    /// The first operand; a signed one is sign-extended.
    a: u64 = 0,
    b: u64 = 0,
    block: []const u8 = "",

    pub fn signedA(op: Op) i64 {
        return @bitCast(op.a);
    }

    pub fn signedB(op: Op) i64 {
        return @bitCast(op.b);
    }
};

pub const Iterator = struct {
    c: Cursor,
    enc: form.Encoding,

    pub fn init(expression: []const u8, enc: form.Encoding) Iterator {
        return .{ .c = .at(expression, 0), .enc = enc };
    }

    /// The offset of the next operation.
    pub fn pos(it: *const Iterator) u64 {
        return it.c.pos();
    }

    pub fn next(it: *Iterator) Error!?Op {
        const c = &it.c;
        if (c.atEnd()) return null;
        const off = c.pos();
        const code = try c.int(u8);
        var op: Op = .{ .code = code, .off = off };
        switch (code) {
            OP.addr => op.a = try c.sized(it.enc.addr_size),
            OP.const1u, OP.pick, OP.deref_size, OP.xderef_size => op.a = try c.int(u8),
            OP.const1s => op.a = signed(try c.int(i8)),
            OP.const2u, OP.call2 => op.a = try c.int(u16),
            OP.const2s, OP.skip, OP.bra => op.a = signed(try c.int(i16)),
            OP.const4u, OP.call4, OP.GNU_parameter_ref => op.a = try c.int(u32),
            OP.const4s => op.a = signed(try c.int(i32)),
            OP.const8u, OP.const8s => op.a = try c.int(u64),
            OP.constu, OP.plus_uconst, OP.regx, OP.piece, OP.addrx, OP.constx => op.a = try c.uleb(),
            OP.convert, OP.reinterpret, OP.GNU_convert, OP.GNU_reinterpret, OP.GNU_addr_index, OP.GNU_const_index => op.a = try c.uleb(),
            OP.consts, OP.fbreg, OP.breg0...OP.breg31 => op.a = signed(try c.sleb()),
            OP.bregx => {
                op.a = try c.uleb();
                op.b = signed(try c.sleb());
            },
            OP.bit_piece, OP.regval_type, OP.GNU_regval_type => {
                op.a = try c.uleb();
                op.b = try c.uleb();
            },
            OP.deref_type, OP.xderef_type, OP.GNU_deref_type => {
                op.a = try c.int(u8);
                op.b = try c.uleb();
            },
            OP.const_type, OP.GNU_const_type => {
                op.a = try c.uleb();
                op.block = try c.bytes(try c.int(u8));
            },
            OP.implicit_value, OP.entry_value, OP.GNU_entry_value => op.block = try c.bytes(try c.uleb()),
            OP.implicit_pointer, OP.GNU_implicit_pointer => {
                op.a = try c.sized(refSize(it.enc));
                op.b = signed(try c.sleb());
            },
            OP.call_ref, gnu_variable_value => op.a = try c.sized(refSize(it.enc)),
            OP.lit0...OP.lit31, OP.reg0...OP.reg31 => {},
            OP.deref, OP.dup, OP.drop, OP.over, OP.swap, OP.rot, OP.xderef, OP.abs, OP.@"and", OP.div, OP.minus, OP.mod, OP.mul, OP.neg => {},
            OP.not, OP.@"or", OP.plus, OP.shl, OP.shr, OP.shra, OP.xor, OP.eq, OP.ge, OP.gt, OP.le, OP.lt, OP.ne, OP.nop => {},
            OP.push_object_address, OP.form_tls_address, OP.call_frame_cfa, OP.stack_value, OP.GNU_push_tls_address, OP.GNU_uninit => {},
            else => return error.UnknownOperation,
        }
        return op;
    }
};

fn signed(x: i64) u64 {
    return @bitCast(x);
}

/// A reference's size, an address's in DWARF 2.
fn refSize(enc: form.Encoding) u8 {
    return if (enc.version <= 2) enc.addr_size else enc.offsetSize();
}
