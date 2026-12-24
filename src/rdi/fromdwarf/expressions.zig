//! DWARF's location expressions as RDI locations: the few shapes RDI has a
//! form for as that, everything else as bytecode. An expression that needs
//! what a debugger does not know (another frame's registers, a value in
//! pieces) has no location.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const eval = @import("../eval.zig");
const regs = @import("../regs.zig");
const model = @import("../make/model.zig");
const bytecode = @import("../make/bytecode.zig");
const location = @import("../frompdb/cv2r/location.zig");
const context = @import("context.zig");

const AT = std.dwarf.AT;
const ATE = std.dwarf.ATE;
const OP = std.dwarf.OP;
const Allocator = std.mem.Allocator;
const Context = context.Context;
const Op = dwarf.expr.Op;

/// What the offsets of a procedure's variables are from.
pub const Frame = union(enum) {
    none,
    reg: struct { code: u8, off: i64 },
    /// The stack pointer before the call pushed anything.
    cfa,
    /// What the procedure's own location computes.
    procedure,
};

/// Where an expression stands.
pub const Env = struct {
    c: *Context,
    unit: u32,
    frame: Frame = .none,
    /// The size of what it places, 0 where that is not known.
    size: u32 = 0,
};

/// RDI's code of a DWARF register of x64 (its psABI's figure 3.36).
pub fn regCode(n: u64) ?u8 {
    const low = [_]regs.RegCodeX64{ .rax, .rdx, .rcx, .rbx, .rsi, .rdi, .rbp, .rsp, .r8, .r9, .r10, .r11, .r12, .r13, .r14, .r15, .rip };
    if (n < low.len) return @backingInt(low[@intCast(n)]);
    // the vector registers by their whole
    if (17 <= n and n <= 32) return @intCast(@backingInt(regs.RegCodeX64.zmm0) + (n - 17));
    if (67 <= n and n <= 82) return @intCast(@backingInt(regs.RegCodeX64.zmm0) + 16 + (n - 67));
    return null;
}

/// The operations of an expression, those that do nothing left out; null
/// where one is not known.
fn operations(env: Env, expression: []const u8) Allocator.Error!?[]const Op {
    var out: std.ArrayList(Op) = .empty;
    var it: dwarf.expr.Iterator = .init(expression, env.c.f.units[env.unit].header.encoding);
    while (it.next() catch return null) |op| {
        if (op.code != OP.GNU_uninit) try out.append(env.c.arena, op);
    }
    return out.items;
}

/// What a frame base's expression says variables are from.
pub fn frameOf(env: Env, expression: []const u8) Allocator.Error!Frame {
    const ops = try operations(env, expression) orelse return .none;
    if (ops.len == 1) switch (ops[0].code) {
        OP.reg0...OP.reg31 => |x| return if (regCode(x - OP.reg0)) |code| .{ .reg = .{ .code = code, .off = 0 } } else .none,
        OP.breg0...OP.breg31 => |x| return if (regCode(x - OP.breg0)) |code| .{ .reg = .{ .code = code, .off = ops[0].signedA() } } else .none,
        OP.call_frame_cfa => return .cfa,
        else => {},
    };
    return .procedure;
}

/// Without a piece that is all of the variable, as GCC writes a record or
/// a union held in one register.
fn whole(env: Env, ops: []const Op) []const Op {
    if (ops.len < 2 or env.size == 0) return ops;
    const last = ops[ops.len - 1];
    if (last.code != OP.piece or last.a < env.size) return ops;
    for (ops[0 .. ops.len - 1]) |op| if (op.code == OP.piece or op.code == OP.bit_piece) return ops;
    return ops[0 .. ops.len - 1];
}

/// The location an expression computes; null for one RDI cannot express,
/// and for an address of what the linker dropped.
pub fn toLocation(env: Env, expression: []const u8) Allocator.Error!?model.Location {
    const c = env.c;
    const ops = whole(env, try operations(env, expression) orelse return null);
    if (ops.len == 0) return null;
    const first = ops[0];
    if (ops.len == 1) switch (first.code) {
        OP.reg0...OP.reg31 => return regValue(first.code - OP.reg0),
        OP.regx => return regValue(first.a),
        OP.breg0...OP.breg31 => return regAddress(c, first.code - OP.breg0, first.signedA()),
        OP.bregx => return regAddress(c, first.a, first.signedB()),
        OP.fbreg => if (env.frame == .reg) {
            const f = env.frame.reg;
            return try location.fromAddrRegOff(c.arena, .x64, f.code, 8, 0, f.off +% first.signedA(), false);
        },
        OP.addr, OP.addrx, OP.GNU_addr_index => return .{ .kind = .module_off, .offset = c.voffFromAddress(address(env, first) orelse return null) orelse return null },
        OP.implicit_value => return .{ .kind = .constant_data_off, .value_data = first.block },
        else => {},
    };
    if (ops.len == 2 and isTls(ops[1])) {
        return .{ .kind = .tls_off, .offset = tlsOffset(c, constant(env, first) orelse return null) orelse return null };
    }
    var w: Writer = .{ .env = env };
    if (!try w.write(ops, expression.len)) return null;
    return .{ .kind = if (w.is_value) .val_bytecode_stream else .addr_bytecode_stream, .bytecode = w.code };
}

fn regValue(n: u64) ?model.Location {
    return .{ .kind = .val_reg, .reg_code = regCode(n) orelse return null };
}

fn regAddress(c: *const Context, n: u64, off: i64) Allocator.Error!?model.Location {
    return try location.fromAddrRegOff(c.arena, .x64, regCode(n) orelse return null, 8, 0, off, false);
}

fn isTls(op: Op) bool {
    return op.code == OP.form_tls_address or op.code == OP.GNU_push_tls_address;
}

fn address(env: Env, op: Op) ?u64 {
    return if (op.code == OP.addr) op.a else env.c.f.addressAt(env.unit, op.a);
}

/// The number an operation pushes that is known now.
fn constant(env: Env, op: Op) ?u64 {
    return switch (op.code) {
        OP.lit0...OP.lit31 => op.code - OP.lit0,
        OP.addr, OP.addrx, OP.GNU_addr_index => address(env, op),
        OP.constx, OP.GNU_const_index => env.c.f.addressAt(env.unit, op.a),
        OP.const1u, OP.const2u, OP.const4u, OP.const8u, OP.constu => op.a,
        OP.const1s, OP.const2s, OP.const4s, OP.const8s, OP.consts => op.a,
        else => null,
    };
}

/// The offset in a thread's storage of what a compiler gives as an address
/// in the image's template of it (LLVM) or as an offset already (GCC).
fn tlsOffset(c: *const Context, v: u64) ?u64 {
    const tls = c.info.tls_header;
    const size = (tls.raw_data_end -| tls.raw_data_start) + tls.zero_fill_size;
    if (v < size) return v;
    const off = std.math.sub(u64, v, tls.raw_data_start) catch return null;
    return if (off < size) off else null;
}

/// Arithmetic on 8 bytes of the group `group`.
fn arith(group: eval.EvalTypeGroup) u64 {
    return @as(u64, @backingInt(group)) | (8 << 8);
}

const Writer = struct {
    env: Env,
    code: model.EvalBytecode = .{},
    /// How many values the expression has on the stack; null after a jump
    /// always taken.
    depth: ?u32 = 0,
    is_value: bool = false,
    jumps: std.ArrayList(Jump) = .empty,

    /// A jump forward whose length is known at its target.
    const Jump = struct { op: *model.EvalBytecodeOp, after: u32, target: u64, depth: u32 };

    fn push(w: *Writer, op: eval.EvalOp, p: u64) Allocator.Error!*model.EvalBytecodeOp {
        return bytecode.pushOp(w.env.c.arena, &w.code, op, p);
    }

    /// Takes `pops` values and leaves `pushes`; false where there are not
    /// as many.
    fn stack(w: *Writer, pops: u32, pushes: u32) bool {
        const d = w.depth orelse return false;
        if (d < pops) return false;
        w.depth = d - pops + pushes;
        return true;
    }

    /// Ends the jumps to `at`; false where the stacks differ.
    fn land(w: *Writer, at: u64) bool {
        for (w.jumps.items) |*j| {
            if (j.target != at) continue;
            const d = w.depth orelse j.depth;
            if (d != j.depth) return false;
            w.depth = d;
            j.op.p = w.code.encoded_size - j.after;
            if (j.op.p > std.math.maxInt(u16)) return false;
        }
        return true;
    }

    /// The bytecode of `ops`, of an expression of `len` bytes; false where
    /// one has none.
    fn write(w: *Writer, ops: []const Op, len: u64) Allocator.Error!bool {
        var i: usize = 0;
        while (i < ops.len) : (i += 1) {
            const op = ops[i];
            if (!w.land(op.off)) return false;
            if (op.code == OP.stack_value) {
                if (i + 1 != ops.len) return false;
                w.is_value = true;
                continue;
            }
            if (i + 1 < ops.len and isTls(ops[i + 1])) {
                const off = tlsOffset(w.env.c, constant(w.env, op) orelse return false) orelse return false;
                _ = try w.push(.tls_off, off);
                if (!w.stack(0, 1)) return false;
                i += 1;
                continue;
            }
            if (!try w.one(op)) return false;
        }
        if (!w.land(len)) return false;
        for (w.jumps.items) |j| {
            // into an operation, or past the end
            if (j.target != len and !isStart(ops, j.target)) return false;
        }
        // DWARF's result is the top value, RDI's the bottom one
        var d = w.depth orelse return false;
        if (d == 0) return false;
        while (d > 1) : (d -= 1) {
            _ = try w.push(.swap, 0);
            _ = try w.push(.pop, 0);
        }
        return true;
    }

    fn isStart(ops: []const Op, off: u64) bool {
        for (ops) |op| if (op.off == off) return true;
        return false;
    }

    fn jump(w: *Writer, op: Op, kind: eval.EvalOp) Allocator.Error!bool {
        const d = w.depth orelse return false;
        // from the end of its two bytes of length
        const target = @as(i64, @intCast(op.off + 3)) + op.signedA();
        if (target <= @as(i64, @intCast(op.off))) return false;
        const node = try w.push(kind, 0);
        try w.jumps.append(w.env.c.arena, .{ .op = node, .after = w.code.encoded_size, .target = @intCast(target), .depth = d });
        return true;
    }

    fn regOffset(w: *Writer, reg: u64, off: i64) Allocator.Error!bool {
        const code = regCode(reg) orelse return false;
        _ = try w.push(.reg_read, eval.encodeRegReadParam(code, 8, 0));
        return w.offset(off);
    }

    /// `off` added to what was just pushed.
    fn offset(w: *Writer, off: i64) Allocator.Error!bool {
        if (off != 0) {
            try bytecode.pushSconst(w.env.c.arena, &w.code, off);
            _ = try w.push(.add, arith(.u));
        }
        return w.stack(0, 1);
    }

    fn math(w: *Writer, op: eval.EvalOp, group: eval.EvalTypeGroup, pops: u32) Allocator.Error!bool {
        _ = try w.push(op, arith(group));
        return w.stack(pops, 1);
    }

    fn one(w: *Writer, op: Op) Allocator.Error!bool {
        const c = w.env.c;
        switch (op.code) {
            OP.nop => return true,
            OP.addr, OP.addrx, OP.GNU_addr_index => {
                const voff = c.voffFromAddress(address(w.env, op) orelse return false) orelse return false;
                _ = try w.push(.module_off, voff);
                return w.stack(0, 1);
            },
            OP.lit0...OP.lit31, OP.const1u, OP.const2u, OP.const4u, OP.const8u, OP.constu, OP.constx, OP.GNU_const_index => {
                try bytecode.pushUconst(c.arena, &w.code, constant(w.env, op) orelse return false);
                return w.stack(0, 1);
            },
            OP.const1s, OP.const2s, OP.const4s, OP.const8s, OP.consts => {
                try bytecode.pushSconst(c.arena, &w.code, op.signedA());
                return w.stack(0, 1);
            },
            OP.breg0...OP.breg31 => return w.regOffset(op.code - OP.breg0, op.signedA()),
            OP.bregx => return w.regOffset(op.a, op.signedB()),
            OP.regval_type, OP.GNU_regval_type => return try w.regOffset(op.a, 0) and try w.convert(op.b),
            OP.fbreg => switch (w.env.frame) {
                .none => return false,
                .reg => |f| {
                    _ = try w.push(.reg_read, eval.encodeRegReadParam(f.code, 8, 0));
                    return w.offset(f.off +% op.signedA());
                },
                .cfa => {
                    _ = try w.push(.push_cfa, 0);
                    return w.offset(op.signedA());
                },
                .procedure => {
                    _ = try w.push(.frame_off, op.a);
                    return w.stack(0, 1);
                },
            },
            OP.call_frame_cfa => {
                _ = try w.push(.push_cfa, 0);
                return w.stack(0, 1);
            },
            OP.dup => return w.pick(0),
            OP.over => return w.pick(1),
            OP.pick => return w.pick(op.a),
            OP.drop => {
                _ = try w.push(.pop, 0);
                return w.stack(1, 0);
            },
            OP.swap => {
                _ = try w.push(.swap, 0);
                return w.stack(2, 2);
            },
            OP.deref => return w.read(8),
            OP.deref_size => return w.read(op.a),
            OP.deref_type, OP.GNU_deref_type => return try w.read(op.a) and try w.convert(op.b),
            OP.convert, OP.GNU_convert => return w.convert(op.a),
            OP.abs => return w.math(.abs, .s, 1),
            OP.neg => return w.math(.neg, .s, 1),
            OP.not => return w.math(.bit_not, .u, 1),
            OP.@"and" => return w.math(.bit_and, .u, 2),
            OP.@"or" => return w.math(.bit_or, .u, 2),
            OP.xor => return w.math(.bit_xor, .u, 2),
            OP.plus => return w.math(.add, .u, 2),
            OP.minus => return w.math(.sub, .u, 2),
            OP.mul => return w.math(.mul, .u, 2),
            // the one division is signed, the remainder is not
            OP.div => return w.math(.div, .s, 2),
            OP.mod => return w.math(.mod, .u, 2),
            OP.shl => return w.math(.lshift, .u, 2),
            OP.shr => return w.math(.rshift, .u, 2),
            OP.shra => return w.math(.rshift, .s, 2),
            OP.eq => return w.math(.eq_eq, .s, 2),
            OP.ne => return w.math(.nt_eq, .s, 2),
            OP.lt => return w.math(.less, .s, 2),
            OP.gt => return w.math(.grtr, .s, 2),
            OP.le => return w.math(.ls_eq, .s, 2),
            OP.ge => return w.math(.gr_eq, .s, 2),
            OP.plus_uconst => {
                if (op.a == 0) return true;
                try bytecode.pushUconst(c.arena, &w.code, op.a);
                _ = try w.push(.add, arith(.u));
                return w.stack(1, 1);
            },
            OP.bra => return w.stack(1, 0) and try w.jump(op, .cond),
            OP.skip => {
                if (!try w.jump(op, .skip)) return false;
                w.depth = null;
                return true;
            },
            else => return false,
        }
    }

    fn pick(w: *Writer, n: u64) Allocator.Error!bool {
        if (n >= w.depth orelse return false) return false;
        _ = try w.push(.pick, n);
        return w.stack(0, 1);
    }

    fn read(w: *Writer, size: u64) Allocator.Error!bool {
        if (size == 0 or size > 8) return false;
        _ = try w.push(.mem_read, size);
        return w.stack(1, 1);
    }

    /// To the base type at `off` of the unit, 0 for the one that addresses
    /// have. Values stand as 64 bits, a signed one with its sign.
    fn convert(w: *Writer, off: u64) Allocator.Error!bool {
        if ((w.depth orelse 0) == 0) return false;
        if (off == 0) return true;
        const f = w.env.c.f;
        const r = f.target(w.env.unit, .{ .unit_ref = off }) orelse return false;
        const size = (f.attr(r, AT.byte_size) orelse return false).toUnsigned() orelse return false;
        const op: eval.EvalOp = switch ((f.attr(r, AT.encoding) orelse return false).toUnsigned() orelse return false) {
            ATE.signed, ATE.signed_char => .trunc_signed,
            ATE.unsigned, ATE.unsigned_char, ATE.boolean, ATE.address => .trunc,
            else => return false,
        };
        if (size == 0 or size > 8) return false;
        if (size < 8) _ = try w.push(op, size * 8);
        return true;
    }
};
