//! The operations of a DWARF expression as RDI bytecode, following what is
//! on the stack: how many values, and of which type each is. An operation
//! there is no bytecode for, or none that computes the same, makes the
//! whole expression have none.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const eval = @import("../eval.zig");
const regs = @import("../regs.zig");
const model = @import("../make/model.zig");
const bytecode = @import("../make/bytecode.zig");
const expressions = @import("expressions.zig");
const values = @import("values.zig");

const OP = std.dwarf.OP;
const Allocator = std.mem.Allocator;
const Env = expressions.Env;
const Kind = values.Kind;
const Op = dwarf.expr.Op;

/// Arithmetic on 8 bytes of the group `group`.
fn arith(group: eval.EvalTypeGroup) u64 {
    return @as(u64, @backingInt(group)) | (8 << 8);
}

pub const Writer = struct {
    env: Env,
    code: model.EvalBytecode = .{},
    /// The kinds of the values on the stack, the top one last.
    stack: std.ArrayList(Kind) = .empty,
    /// After a jump always taken, until one lands.
    dead: bool = false,
    is_value: bool = false,
    jumps: std.ArrayList(Jump) = .empty,

    /// A jump forward whose length is known at its target.
    const Jump = struct { op: *model.EvalBytecodeOp, after: u32, target: u64, stack: []const Kind };

    pub fn push(w: *Writer, op: eval.EvalOp, p: u64) Allocator.Error!*model.EvalBytecodeOp {
        return bytecode.pushOp(w.env.c.arena, &w.code, op, p);
    }

    /// What an address is on the stack.
    fn generic(w: *const Writer) Kind {
        return .generic(w.env.c.addressSize());
    }

    /// Reads the register `code` for an address.
    fn readRegister(w: *Writer, code: u8) Allocator.Error!void {
        _ = try w.push(.reg_read, eval.encodeRegReadParam(code, w.env.c.addressSize(), 0));
    }

    /// Gives the generic value on top, of 32 bits, the sign it has.
    fn signTop(w: *Writer) Allocator.Error!void {
        _ = try w.push(.trunc_signed, 32);
    }

    /// A value of kind `k` is on the stack.
    fn pushed(w: *Writer, k: Kind) Allocator.Error!bool {
        try w.stack.append(w.env.c.arena, k);
        return true;
    }

    fn top(w: *const Writer) ?Kind {
        const s = w.stack.items;
        return if (s.len == 0 or w.dead) null else s[s.len - 1];
    }

    /// Ends the jumps to `at`; false where the stacks differ.
    fn land(w: *Writer, at: u64) Allocator.Error!bool {
        for (w.jumps.items) |*j| {
            if (j.target != at) continue;
            if (w.dead) {
                w.stack.clearRetainingCapacity();
                try w.stack.appendSlice(w.env.c.arena, j.stack);
                w.dead = false;
            } else {
                if (j.stack.len != w.stack.items.len) return false;
                for (j.stack, w.stack.items) |a, b| if (!a.eql(b)) return false;
            }
            j.op.p = w.code.encoded_size - j.after;
            if (j.op.p > std.math.maxInt(u16)) return false;
        }
        return true;
    }

    /// The bytecode of `ops`, which end at byte `len` of the expression,
    /// with one value left on the stack; false where there is none.
    pub fn write(w: *Writer, ops: []const Op, len: u64) Allocator.Error!bool {
        w.is_value = false;
        var i: usize = 0;
        while (i < ops.len) : (i += 1) {
            const op = ops[i];
            if (!try w.land(op.off)) return false;
            if (op.code == OP.stack_value) {
                if (i + 1 != ops.len) return false;
                w.is_value = true;
                continue;
            }
            if (i + 1 < ops.len and expressions.isTls(ops[i + 1])) {
                const off = expressions.tlsOffset(w.env.c, expressions.constant(w.env, op) orelse return false) orelse return false;
                _ = try w.push(.tls_off, off);
                _ = try w.pushed(w.generic());
                i += 1;
                continue;
            }
            if (!try w.one(op)) return false;
        }
        if (!try w.land(len)) return false;
        for (w.jumps.items) |j| {
            // into an operation, or past the end
            if (j.target != len and !isStart(ops, j.target)) return false;
        }
        const result = w.top() orelse return false;
        if (result.isFloat() and !w.is_value) return false;
        // DWARF's result is the top value, RDI's the bottom one
        for (1..w.stack.items.len) |_| {
            _ = try w.push(.swap, 0);
            _ = try w.push(.pop, 0);
        }
        w.stack.clearRetainingCapacity();
        return w.pushed(result);
    }

    /// Takes what is on the stack as `size` bits from bit `off` on of the
    /// value in pieces.
    pub fn piece(w: *Writer, size: u64, off: u64) Allocator.Error!void {
        if (off == 0 and size % 8 == 0) {
            _ = try w.push(.partial_value, size / 8);
        } else _ = try w.push(.partial_value_bit, (size << 32) | off);
        w.stack.clearRetainingCapacity();
    }

    fn isStart(ops: []const Op, off: u64) bool {
        for (ops) |op| if (op.off == off) return true;
        return false;
    }

    fn jump(w: *Writer, op: Op, kind: eval.EvalOp) Allocator.Error!bool {
        if (w.dead) return false;
        // from the end of its two bytes of length
        const target = @as(i64, @intCast(op.off + 3)) + op.signedA();
        if (target <= @as(i64, @intCast(op.off))) return false;
        const node = try w.push(kind, 0);
        const a = w.env.c.arena;
        try w.jumps.append(a, .{ .op = node, .after = w.code.encoded_size, .target = @intCast(target), .stack = try a.dupe(Kind, w.stack.items) });
        return true;
    }

    fn regOffset(w: *Writer, reg: u64, off: i64) Allocator.Error!bool {
        try w.readRegister(expressions.regCode(w.env.c.arch(), reg) orelse return false);
        return w.offset(off);
    }

    /// `off` added to what was just read.
    fn offset(w: *Writer, off: i64) Allocator.Error!bool {
        if (off != 0) {
            try bytecode.pushSconst(w.env.c.arena, &w.code, off);
            _ = try w.push(.add, arith(.u));
            try w.wrap(w.generic());
        }
        return w.pushed(w.generic());
    }

    /// Makes the top value one that an integer of kind `k` can be.
    fn wrap(w: *Writer, k: Kind) Allocator.Error!void {
        if (k.isFloat() or k.size == 8) return;
        _ = try w.push(if (k.group == .signed) .trunc_signed else .trunc, @as(u64, k.size) * 8);
    }

    fn unary(w: *Writer, op: eval.EvalOp) Allocator.Error!bool {
        const k = w.top() orelse return false;
        if (op == .bit_not and k.isFloat()) return false;
        if (op == .abs and k.group == .unsigned) return true;
        if (op == .abs and k.group == .generic and k.size == 4) try w.signTop();
        _ = try w.push(op, arith(if (op == .bit_not) .u else k.evalGroup(.s)));
        try w.wrap(k);
        return true;
    }

    /// The kind of the two values on top, which an operation wants to be
    /// of one type.
    fn pair(w: *const Writer) ?Kind {
        const s = w.stack.items;
        if (w.dead or s.len < 2) return null;
        const a = s[s.len - 2];
        const b = s[s.len - 1];
        if (a.eql(b)) return a;
        return if (!a.isFloat() and !b.isFloat() and a.size == b.size and a.size == w.env.c.addressSize()) a else null;
    }

    /// `op` on two values; one of `generic_group` where they are generic.
    fn binary(w: *Writer, op: eval.EvalOp, generic_group: eval.EvalTypeGroup) Allocator.Error!bool {
        const k = w.pair() orelse return false;
        const group = k.evalGroup(generic_group);
        if (k.isFloat() and !op.typeGroupCompatible(group)) return false;
        const compares = switch (op) {
            .eq_eq, .nt_eq, .less, .grtr, .ls_eq, .gr_eq => true,
            else => false,
        };
        // RDI's readers compare two floats' bytes for equality
        if (k.isFloat() and (op == .eq_eq or op == .nt_eq)) return false;
        if (k.group == .generic and k.size == 4 and group == .s) {
            try w.signTop();
            _ = try w.push(.swap, 0);
            try w.signTop();
            _ = try w.push(.swap, 0);
        }
        _ = try w.push(op, arith(group));
        w.stack.items.len -= 2;
        if (!compares) try w.wrap(k);
        return w.pushed(if (compares) w.generic() else k);
    }

    /// Shifts the second value by the top one, `arithmetic` by its sign.
    fn shift(w: *Writer, op: eval.EvalOp, arithmetic: bool) Allocator.Error!bool {
        const s = w.stack.items;
        if (w.dead or s.len < 2) return false;
        const k = s[s.len - 2];
        if (k.isFloat() or s[s.len - 1].isFloat()) return false;
        const extends: Kind.Group = if (arithmetic) .signed else .unsigned;
        if (op == .rshift and k.size < 8 and k.group != extends) {
            _ = try w.push(.swap, 0);
            try w.wrap(.{ .group = extends, .size = k.size });
            _ = try w.push(.swap, 0);
        }
        _ = try w.push(op, arith(if (arithmetic) .s else .u));
        try w.wrap(k);
        w.stack.items.len -= 1;
        return true;
    }

    fn pick(w: *Writer, n: u64) Allocator.Error!bool {
        const s = w.stack.items;
        if (w.dead or n >= s.len) return false;
        _ = try w.push(.pick, n);
        return w.pushed(s[s.len - 1 - @as(usize, @intCast(n))]);
    }

    /// Reads `size` bytes at the address on top as a value of kind `k`.
    fn read(w: *Writer, size: u64, k: Kind) Allocator.Error!bool {
        const at = w.top() orelse return false;
        if (at.isFloat() or size == 0 or size > 8) return false;
        if (k.group != .generic and k.size != size) return false;
        _ = try w.push(.mem_read, size);
        if (k.group == .signed) try w.wrap(k);
        w.stack.items.len -= 1;
        return w.pushed(k);
    }

    /// A register as the function began, for a reader that finds it in the
    /// caller.
    fn entryValue(w: *Writer, expression: []const u8) Allocator.Error!bool {
        const r = try expressions.entryRegister(w.env, expression) orelse return false;
        // a value here is 8 bytes, a vector may be more
        const size = @min(8, expressions.registerSize(w.env.c, r.code));
        if (r.code >= @backingInt(regs.RegCodeX64.zmm0) and w.env.size > 8) return false;
        _ = try w.push(.call_site_value, 1 + @as(u64, eval.EvalOp.info(.reg_read).decodes));
        _ = try w.push(.reg_read, eval.encodeRegReadParam(r.code, size, 0));
        return w.offset(r.off);
    }

    fn kindAt(w: *const Writer, off: u64) ?Kind {
        return values.kindAt(w.env.c.f, w.env.unit, off);
    }

    /// The register `reg` as a value of the type at `off`.
    fn regTyped(w: *Writer, reg: u64, off: u64) Allocator.Error!bool {
        const k = w.kindAt(off) orelse return false;
        const code = expressions.regCode(w.env.c.arch(), reg) orelse return false;
        _ = try w.push(.reg_read, eval.encodeRegReadParam(code, k.size, 0));
        if (k.group == .signed) try w.wrap(k);
        return w.pushed(k);
    }

    /// The constant `data` of the type at `off`.
    fn constTyped(w: *Writer, off: u64, data: []const u8) Allocator.Error!bool {
        const k = w.kindAt(off) orelse return false;
        if (data.len != k.size) return false;
        try bytecode.pushUconst(w.env.c.arena, &w.code, std.mem.readVarInt(u64, data, .little));
        if (k.group == .signed) try w.wrap(k);
        return w.pushed(k);
    }

    fn convert(w: *Writer, off: u64) Allocator.Error!bool {
        const in = w.top() orelse return false;
        const out = w.kindAt(off) orelse return false;
        const a = w.env.c.arena;
        if (in.isFloat() and out.isFloat()) {
            if (in.size != out.size) try bytecode.pushConvert(a, &w.code, in.evalGroup(.s), out.evalGroup(.s));
        } else if (in.isFloat()) {
            // RDI's readers go through a signed integer
            if (out.group == .unsigned and out.size == 8) return false;
            try bytecode.pushConvert(a, &w.code, in.evalGroup(.s), .s);
            try w.wrap(out);
        } else if (out.isFloat()) {
            // whether a generic one has a sign is not said
            if (in.group == .generic) return false;
            try bytecode.pushConvert(a, &w.code, in.evalGroup(.s), out.evalGroup(.s));
        } else if (!in.eql(out)) try w.wrap(out);
        w.stack.items[w.stack.items.len - 1] = out;
        return true;
    }

    /// The top value's bytes as another type's.
    fn reinterpret(w: *Writer, off: u64) Allocator.Error!bool {
        const in = w.top() orelse return false;
        const out = w.kindAt(off) orelse return false;
        if (in.size != out.size) return false;
        if (in.group == .signed) try w.wrap(.{ .group = .unsigned, .size = in.size });
        if (out.group == .signed) try w.wrap(out);
        w.stack.items[w.stack.items.len - 1] = out;
        return true;
    }

    fn one(w: *Writer, op: Op) Allocator.Error!bool {
        const c = w.env.c;
        switch (op.code) {
            OP.nop => return true,
            OP.addr, OP.addrx, OP.GNU_addr_index => {
                const voff = c.voffFromAddress(expressions.address(w.env, op) orelse return false) orelse return false;
                _ = try w.push(.module_off, voff);
                return w.pushed(w.generic());
            },
            OP.lit0...OP.lit31, OP.const1u, OP.const2u, OP.const4u, OP.const8u, OP.constu, OP.constx, OP.GNU_const_index => {
                try bytecode.pushUconst(c.arena, &w.code, expressions.constant(w.env, op) orelse return false);
                return w.pushed(w.generic());
            },
            OP.const1s, OP.const2s, OP.const4s, OP.const8s, OP.consts => {
                try bytecode.pushSconst(c.arena, &w.code, op.signedA());
                try w.wrap(w.generic());
                return w.pushed(w.generic());
            },
            OP.const_type, OP.GNU_const_type => return w.constTyped(op.a, op.block),
            OP.breg0...OP.breg31 => return w.regOffset(op.code - OP.breg0, op.signedA()),
            OP.bregx => return w.regOffset(op.a, op.signedB()),
            OP.regval_type, OP.GNU_regval_type => return w.regTyped(op.a, op.b),
            OP.entry_value, OP.GNU_entry_value => return w.entryValue(op.block),
            OP.fbreg => switch (w.env.frame) {
                .none => return false,
                .reg => |f| {
                    try w.readRegister(f.code);
                    return w.offset(f.off +% op.signedA());
                },
                .cfa => {
                    _ = try w.push(.push_cfa, 0);
                    return w.offset(op.signedA());
                },
                .procedure => {
                    _ = try w.push(.frame_off, op.a);
                    return w.pushed(w.generic());
                },
            },
            OP.call_frame_cfa => {
                _ = try w.push(.push_cfa, 0);
                return w.pushed(w.generic());
            },
            OP.dup => return w.pick(0),
            OP.over => return w.pick(1),
            OP.pick => return w.pick(op.a),
            OP.drop => {
                if (w.top() == null) return false;
                _ = try w.push(.pop, 0);
                w.stack.items.len -= 1;
                return true;
            },
            OP.swap => {
                const s = w.stack.items;
                if (w.dead or s.len < 2) return false;
                _ = try w.push(.swap, 0);
                std.mem.swap(Kind, &s[s.len - 1], &s[s.len - 2]);
                return true;
            },
            OP.deref => return w.read(c.addressSize(), w.generic()),
            OP.deref_size => return w.read(op.a, w.generic()),
            OP.deref_type, OP.GNU_deref_type => return w.read(op.a, w.kindAt(op.b) orelse return false),
            OP.convert, OP.GNU_convert => return w.convert(op.a),
            OP.reinterpret, OP.GNU_reinterpret => return w.reinterpret(op.a),
            OP.abs => return w.unary(.abs),
            OP.neg => return w.unary(.neg),
            OP.not => return w.unary(.bit_not),
            OP.@"and" => return w.binary(.bit_and, .u),
            OP.@"or" => return w.binary(.bit_or, .u),
            OP.xor => return w.binary(.bit_xor, .u),
            OP.plus => return w.binary(.add, .u),
            OP.minus => return w.binary(.sub, .u),
            OP.mul => return w.binary(.mul, .u),
            // a generic division is signed, its remainder is not
            OP.div => return w.binary(.div, .s),
            OP.mod => return w.binary(.mod, .u),
            OP.shl => return w.shift(.lshift, false),
            OP.shr => return w.shift(.rshift, false),
            OP.shra => return w.shift(.rshift, true),
            OP.eq => return w.binary(.eq_eq, .s),
            OP.ne => return w.binary(.nt_eq, .s),
            OP.lt => return w.binary(.less, .s),
            OP.gt => return w.binary(.grtr, .s),
            OP.le => return w.binary(.ls_eq, .s),
            OP.ge => return w.binary(.gr_eq, .s),
            OP.plus_uconst => {
                const k = w.top() orelse return false;
                if (k.isFloat()) return false;
                if (op.a == 0) return true;
                try bytecode.pushUconst(c.arena, &w.code, op.a);
                _ = try w.push(.add, arith(.u));
                try w.wrap(k);
                return true;
            },
            OP.bra => {
                const k = w.top() orelse return false;
                if (k.isFloat()) return false;
                w.stack.items.len -= 1;
                return w.jump(op, .cond);
            },
            OP.skip => {
                if (!try w.jump(op, .skip)) return false;
                w.dead = true;
                return true;
            },
            else => return false,
        }
    }
};
