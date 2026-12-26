//! DWARF's location expressions as RDI locations: the few shapes RDI has a
//! form for as that, everything else as bytecode. An expression that needs
//! what a debugger does not know (another frame's registers) has no
//! location, and a piece of a variable that needs it, or was optimized away,
//! is marked as unknown.

const std = @import("std");
const dwarf = @import("../../dwarf/__root__.zig");
const eval = @import("../eval.zig");
const format = @import("../format.zig");
const regs = @import("../regs.zig");
const model = @import("../make/model.zig");
const bytecode = @import("../make/bytecode.zig");
const location = @import("../frompdb/cv2r/location.zig");
const context = @import("context.zig");
const code = @import("expression_code.zig");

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
    /// Its type, whose padding needs no place.
    type: ?*const model.Type = null,
};

/// RDI's code of a DWARF register of x64 (its psABI's figure 3.36), or of
/// x86 (its psABI's table 2.14).
pub fn regCode(arch: format.Arch, n: u64) ?u8 {
    if (arch == .x86) {
        const x86 = [_]regs.RegCodeX64{ .rax, .rcx, .rdx, .rbx, .rsp, .rbp, .rsi, .rdi, .rip };
        if (n < x86.len) return @backingInt(x86[@intCast(n)]);
        return if (21 <= n and n <= 28) @intCast(@backingInt(regs.RegCodeX64.zmm0) + (n - 21)) else null;
    }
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
    const arch = env.c.arch();
    if (ops.len == 1) switch (ops[0].code) {
        OP.reg0...OP.reg31 => |x| return if (regCode(arch, x - OP.reg0)) |n| .{ .reg = .{ .code = n, .off = 0 } } else .none,
        OP.breg0...OP.breg31 => |x| return if (regCode(arch, x - OP.breg0)) |n| .{ .reg = .{ .code = n, .off = ops[0].signedA() } } else .none,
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
    for (ops[0 .. ops.len - 1]) |op| if (isPiece(op)) return ops;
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
        OP.reg0...OP.reg31 => return regValue(env, first.code - OP.reg0),
        OP.regx => return regValue(env, first.a),
        OP.breg0...OP.breg31 => return regAddress(c, first.code - OP.breg0, first.signedA()),
        OP.bregx => return regAddress(c, first.a, first.signedB()),
        OP.fbreg => if (env.frame == .reg) {
            const f = env.frame.reg;
            return try location.fromAddrRegOff(c.arena, c.arch(), f.code, c.addressSize(), 0, f.off +% first.signedA(), false);
        },
        OP.addr, OP.addrx, OP.GNU_addr_index => return .{ .kind = .module_off, .offset = c.voffFromAddress(address(env, first) orelse return null) orelse return null },
        OP.implicit_value => return if (first.block.len < env.size) null else .{ .kind = .constant_data_off, .value_data = first.block },
        else => {},
    };
    if (ops.len == 2 and isTls(ops[1])) {
        return .{ .kind = .tls_off, .offset = tlsOffset(c, constant(env, first) orelse return null) orelse return null };
    }
    for (ops) |op| if (isPiece(op)) return pieces(env, ops);
    var w: code.Writer = .{ .env = env };
    if (!try compute(&w, ops, expression.len, env.size)) return null;
    return .{ .kind = if (w.is_value) .val_bytecode_stream else .addr_bytecode_stream, .bytecode = w.code };
}

/// What an expression computes, as a value and not a place: DWARF's for
/// what a call gives a parameter.
pub fn toValue(env: Env, expression: []const u8) Allocator.Error!?model.Location {
    const ops = try operations(env, expression) orelse return null;
    if (ops.len == 0) return null;
    var w: code.Writer = .{ .env = env };
    if (!try w.write(ops, expression.len)) return null;
    return .{ .kind = .val_bytecode_stream, .bytecode = w.code };
}

/// RDI's code of the register an expression is, and nothing else.
pub fn registerOf(env: Env, expression: []const u8) Allocator.Error!?u8 {
    const ops = try operations(env, expression) orelse return null;
    if (ops.len != 1) return null;
    return registerOp(env, ops[0]);
}

fn registerOp(env: Env, op: Op) ?u8 {
    const arch = env.c.arch();
    return switch (op.code) {
        OP.reg0...OP.reg31 => regCode(arch, op.code - OP.reg0),
        OP.regx => regCode(arch, op.a),
        else => null,
    };
}

/// A register as the function began, with what an expression adds to it.
pub const EntryRegister = struct { code: u8, off: i64 = 0 };

/// The value of an `OP.entry_value`'s expression where it is of a register,
/// which is all that compilers write.
pub fn entryRegister(env: Env, expression: []const u8) Allocator.Error!?EntryRegister {
    const ops = try operations(env, expression) orelse return null;
    if (ops.len != 1) return null;
    const op = ops[0];
    const arch = env.c.arch();
    if (registerOp(env, op)) |n| return .{ .code = n };
    return switch (op.code) {
        OP.breg0...OP.breg31 => .{ .code = regCode(arch, op.code - OP.breg0) orelse return null, .off = op.signedA() },
        OP.bregx => .{ .code = regCode(arch, op.a) orelse return null, .off = op.signedB() },
        else => null,
    };
}

fn isPiece(op: Op) bool {
    return op.code == OP.piece or op.code == OP.bit_piece;
}

/// Writes `ops`, which end at byte `end`, as `Writer.write` does; false also
/// where they compute a value of less than `size` bytes.
fn compute(w: *code.Writer, ops: []const Op, end: u64, size: u64) Allocator.Error!bool {
    if (ops.len == 2 and ops[1].code == OP.stack_value and w.env.c.addressSize() < size and size <= 8) {
        // compilers mean all of a constant, more than a 32-bit address has
        if (constant(w.env, ops[0])) |x| {
            try bytecode.pushUconst(w.env.c.arena, &w.code, x);
            w.is_value = true;
            return true;
        }
    }
    if (!try w.write(ops, end)) return false;
    return !w.is_value or size <= w.stack.items[0].size;
}

/// The bits a value of RDI's bytecode can have.
const max_value_bits = 512;

/// A variable in pieces (DWARF 5, 2.6.1.2) as bytecode that computes each
/// one and takes it into the value, from the lowest on, a piece that is
/// nowhere or cannot be computed as an unknown one; null where all are.
fn pieces(env: Env, ops: []const Op) Allocator.Error!?model.Location {
    if (env.size == 0) return null;
    // no jump from one piece to another
    for (ops) |op| if (op.code == OP.bra or op.code == OP.skip) return null;
    var out: model.EvalBytecode = .{};
    var known = false;
    var total: u64 = 0;
    var first: usize = 0;
    for (ops, 0..) |op, i| {
        if (!isPiece(op)) continue;
        const room = max_value_bits - total;
        const part: Part = if (op.code == OP.piece) .{ .size = @min(op.a, room / 8) * 8 } else .{ .size = @min(op.a, room), .off = op.b };
        var w: code.Writer = .{ .env = env };
        if (part.size != 0 and i != first and !isShared(env, ops, first) and try piece(&w, ops[first..i], op.off, part)) {
            bytecode.concatInPlace(&out, &w.code);
            known = true;
        } else try bytecode.pushMissing(env.c.arena, &out, env.type, total, total + part.size);
        total += part.size;
        first = i + 1;
    }
    if (first != ops.len or !known) return null;
    try bytecode.pushMissing(env.c.arena, &out, env.type, total, @min(@as(u64, env.size) * 8, max_value_bits));
    return .{ .kind = .val_bytecode_stream, .bytecode = out };
}

/// Whether the piece at `ops[at]` is a register that another piece is too:
/// LLVM says so of pieces it computes from one, and which of them is in it,
/// if any, is not known.
fn isShared(env: Env, ops: []const Op, at: usize) bool {
    const reg = registerPiece(env, ops, at) orelse return false;
    var first: usize = 0;
    for (ops, 0..) |op, i| {
        if (!isPiece(op)) continue;
        if (first != at) if (registerPiece(env, ops, first)) |other| if (std.meta.eql(reg, other)) return true;
        first = i + 1;
    }
    return false;
}

/// The register, and the first bit of it, that the piece at `ops[at]` is.
fn registerPiece(env: Env, ops: []const Op, at: usize) ?struct { u8, u64 } {
    if (at + 1 >= ops.len or !isPiece(ops[at + 1])) return null;
    return .{ registerOp(env, ops[at]) orelse return null, if (ops[at + 1].code == OP.bit_piece) ops[at + 1].b else 0 };
}

/// The bits a piece takes of what its operations place.
const Part = struct {
    size: u64,
    off: u64 = 0,

    /// How many bytes hold them.
    fn byteCount(p: Part) ?u64 {
        const end = std.math.add(u64, p.size, p.off) catch return null;
        if (p.size == 0 or end > max_value_bits) return null;
        return (end + 7) / 8;
    }
};

/// Writes the piece `part` of what `ops` place, which end at byte `end`;
/// false where they place nothing.
fn piece(w: *code.Writer, ops: []const Op, end: u64, part: Part) Allocator.Error!bool {
    const env = w.env;
    const len = part.byteCount() orelse return false;
    const op = ops[0];
    if (ops.len == 1) switch (op.code) {
        OP.reg0...OP.reg31, OP.regx => {
            const n = regCode(env.c.arch(), if (op.code == OP.regx) op.a else op.code - OP.reg0) orelse return false;
            if (len > registerSize(env.c, n)) return false;
            _ = try w.push(.reg_read, eval.encodeRegReadParam(n, @intCast(len), 0));
            try w.piece(part.size, part.off);
            return true;
        },
        OP.implicit_value => return implicitPiece(w, op.block, len, part),
        else => {},
    };
    if (!try compute(w, ops, end, len)) return false;
    if (!w.is_value) _ = try w.push(.mem_read, len);
    try w.piece(part.size, part.off);
    return true;
}

pub fn registerSize(c: *const Context, n: u8) u8 {
    return if (n >= @backingInt(regs.RegCodeX64.zmm0)) 64 else c.addressSize();
}

/// `len` bytes of `data`, in as many pieces as constants take.
fn implicitPiece(w: *code.Writer, data: []const u8, len: u64, part: Part) Allocator.Error!bool {
    if (len > data.len or (len > 8 and (part.off != 0 or part.size % 8 != 0))) return false;
    var at: usize = 0;
    while (at < len) {
        const n: usize = @min(8, @as(usize, @intCast(len)) - at);
        try bytecode.pushUconst(w.env.c.arena, &w.code, std.mem.readVarInt(u64, data[at..][0..n], .little));
        try w.piece(if (len > 8) n * 8 else part.size, part.off);
        at += n;
    }
    return true;
}

/// Null where the register has not all of it.
fn regValue(env: Env, n: u64) ?model.Location {
    const reg = regCode(env.c.arch(), n) orelse return null;
    if (env.size > registerSize(env.c, reg)) return null;
    return .{ .kind = .val_reg, .reg_code = reg };
}

fn regAddress(c: *const Context, n: u64, off: i64) Allocator.Error!?model.Location {
    return try location.fromAddrRegOff(c.arena, c.arch(), regCode(c.arch(), n) orelse return null, c.addressSize(), 0, off, false);
}

pub fn isTls(op: Op) bool {
    return op.code == OP.form_tls_address or op.code == OP.GNU_push_tls_address;
}

pub fn address(env: Env, op: Op) ?u64 {
    return if (op.code == OP.addr) op.a else env.c.f.addressAt(env.unit, op.a);
}

/// The number an operation pushes that is known now.
pub fn constant(env: Env, op: Op) ?u64 {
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
pub fn tlsOffset(c: *const Context, v: u64) ?u64 {
    const tls = c.info.tls_header;
    const size = (tls.raw_data_end -| tls.raw_data_start) + tls.zero_fill_size;
    if (v < size) return v;
    const off = std.math.sub(u64, v, tls.raw_data_start) catch return null;
    return if (off < size) off else null;
}
