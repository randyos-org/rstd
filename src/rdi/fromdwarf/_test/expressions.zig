//! Expressions to locations and bytecode, by hand-made examples.

const std = @import("std");
const dwarf = @import("../../../dwarf/__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const eval = @import("../../eval.zig");
const regs = @import("../../regs.zig");
const model = @import("../../make/model.zig");
const context = @import("../context.zig");
const expressions = @import("../expressions.zig");
const common = @import("common.zig");

const testing = std.testing;
const EvalOp = eval.EvalOp;

const uint = 1 | 8 << 8;
const sint = 2 | 8 << 8;
const rbp = @backingInt(regs.RegCodeX64.rbp);

/// A context over the DWARF 5 program, for its image base and storage.
const Bench = struct {
    opened: common.dwarf_common.Opened,
    info: pe.BinInfo,
    c: context.Context,

    fn init(b: *Bench) !void {
        const image = common.programs[1].image;
        try b.opened.init(image);
        errdefer b.opened.deinit();
        b.info = try .init(b.opened.arena(), image);
        b.c = .{ .arena = b.opened.arena(), .p = undefined, .info = &b.info, .f = &b.opened.file };
    }

    fn at(b: *Bench, expression: []const u8, frame: expressions.Frame) !?model.Location {
        return expressions.toLocation(.{ .c = &b.c, .unit = 0, .frame = frame }, expression);
    }

    const Step = struct { EvalOp, u64 };

    fn expectOps(b: *Bench, kind: anytype, expression: []const u8, frame: expressions.Frame, want: []const Step) !void {
        const loc = try b.at(expression, frame) orelse return error.NoLocation;
        try testing.expectEqual(kind, loc.kind);
        var op = loc.bytecode.first_op;
        for (want) |w| {
            const o = op orelse return error.TooFewOps;
            try testing.expectEqual(w[0], o.op);
            try testing.expectEqual(w[1], o.p);
            op = o.next;
        }
        try testing.expectEqual(null, op);
    }

    fn expectNone(b: *Bench, expression: []const u8) !void {
        try testing.expectEqual(null, try b.at(expression, .cfa));
    }
};

const addr: @import("../../location.zig").LocationKind = .addr_bytecode_stream;
const val: @TypeOf(addr) = .val_bytecode_stream;

test "rdi fromdwarf: expressions RDI has a form for" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // DW_OP_fbreg -20 from rbp + 32
    const local = (try b.at("\x91\x6c", .{ .reg = .{ .code = rbp, .off = 32 } })) orelse return error.NoLocation;
    try testing.expectEqual(.addr_reg_plus_off, local.kind);
    try testing.expectEqual(rbp, local.reg_code);
    try testing.expectEqual(@as(u64, 12), local.offset);
    // DW_OP_reg1 is rdx, DW_OP_reg18 xmm1
    const reg = (try b.at("\x51", .none)) orelse return error.NoLocation;
    try testing.expectEqual(.val_reg, reg.kind);
    try testing.expectEqual(@backingInt(regs.RegCodeX64.rdx), reg.reg_code);
    const vector = (try b.at("\x62", .none)) orelse return error.NoLocation;
    try testing.expectEqual(@backingInt(regs.RegCodeX64.zmm1), vector.reg_code);
    // DW_OP_implicit_value
    const value = (try b.at("\x9e\x02\x34\x12", .none)) orelse return error.NoLocation;
    try testing.expectEqual(.constant_data_off, value.kind);
    try testing.expectEqualStrings("\x34\x12", value.value_data);
    // an offset in the thread's storage as GCC gives it
    const tls = (try b.at("\x0a\x04\x00\xe0", .none)) orelse return error.NoLocation;
    try testing.expectEqual(.tls_off, tls.kind);
    try testing.expectEqual(@as(u64, 4), tls.offset);
}

test "rdi fromdwarf: expressions as bytecode" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    const read = eval.encodeRegReadParam(rbp, 8, 0);
    // from the call frame's address
    try b.expectOps(addr, "\x91\x6c", .cfa, &.{ .{ .push_cfa, 0 }, .{ .const_u8, @bitCast(@as(i64, -20)) }, .{ .trunc_signed, 8 }, .{ .add, uint } });
    try b.expectOps(addr, "\x91\x10", .procedure, &.{.{ .frame_off, 16 }});
    // lit5, stack_value: a value
    try b.expectOps(val, "\x35\x9f", .none, &.{.{ .const_u8, 5 }});
    // breg6 -8, deref, plus_uconst 24
    try b.expectOps(addr, "\x76\x78\x06\x23\x18", .none, &.{ .{ .reg_read, read }, .{ .const_u8, @bitCast(@as(i64, -8)) }, .{ .trunc_signed, 8 }, .{ .add, uint }, .{ .mem_read, 8 }, .{ .const_u8, 24 }, .{ .add, uint } });
    // the remainder is unsigned, the quotient signed, shra signed
    try b.expectOps(val, "\x37\x32\x1d\x32\x1b\x31\x26\x9f", .none, &.{ .{ .const_u8, 7 }, .{ .const_u8, 2 }, .{ .mod, uint }, .{ .const_u8, 2 }, .{ .div, sint }, .{ .const_u8, 1 }, .{ .rshift, sint } });
    // the top of two values is the result
    try b.expectOps(val, "\x31\x32\x9f", .none, &.{ .{ .const_u8, 1 }, .{ .const_u8, 2 }, .{ .swap, 0 }, .{ .pop, 0 } });
}

test "rdi fromdwarf: expressions with branches" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // lit1, bra +4, lit2, skip +1, lit3, stack_value: both ways one value
    try b.expectOps(val, "\x31\x28\x04\x00\x32\x2f\x01\x00\x33\x9f", .none, &.{ .{ .const_u8, 1 }, .{ .cond, 5 }, .{ .const_u8, 2 }, .{ .skip, 2 }, .{ .const_u8, 3 } });
    // backward, into an operation, and to stacks that differ
    try b.expectNone("\x31\x28\xfc\xff\x32\x9f");
    try b.expectNone("\x31\x28\x01\x00\x0a\x01\x00\x9f");
    try b.expectNone("\x31\x28\x01\x00\x32\x33\x9f");
}

test "rdi fromdwarf: expressions without a location" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    try b.expectNone("");
    // code the linker dropped, pieces of what has no size, a sum as the
    // function began, an unknown operation, an empty stack
    try b.expectNone("\x03\x00\x00\x00\x00\x00\x00\x00\x00");
    try b.expectNone("\x50\x93\x04\x51\x93\x04");
    try b.expectNone("\xa3\x03\x72\x00\x1f\x9f");
    try b.expectNone("\xff");
    try b.expectNone("\x22");
}

test "rdi fromdwarf: a register as the function began" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    const rcx = eval.encodeRegReadParam(@backingInt(regs.RegCodeX64.rcx), 8, 0);
    // DW_OP_entry_value of DW_OP_reg2, and GNU's of DW_OP_breg2 0; 5 is the
    // length of the register's read
    for ([_][]const u8{ "\xa3\x01\x52\x9f", "\xf3\x02\x72\x00\x9f" }) |x| {
        try b.expectOps(val, x, .none, &.{ .{ .call_site_value, 5 }, .{ .reg_read, rcx } });
    }
    try b.expectOps(val, "\xa3\x01\x52\x23\x04\x9f", .none, &.{ .{ .call_site_value, 5 }, .{ .reg_read, rcx }, .{ .const_u8, 4 }, .{ .add, uint } });
    // a vector is more than a value here
    const env: expressions.Env = .{ .c = &b.c, .unit = 0, .size = 16 };
    try testing.expectEqual(null, try expressions.toLocation(env, "\xa3\x01\x61\x9f"));
}

test "rdi fromdwarf: a piece that is the whole variable" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // DW_OP_reg3, DW_OP_piece 4
    const expression = "\x53\x93\x04";
    const env: expressions.Env = .{ .c = &b.c, .unit = 0, .size = 4 };
    const reg = (try expressions.toLocation(env, expression)) orelse return error.NoLocation;
    try testing.expectEqual(.val_reg, reg.kind);
    try testing.expectEqual(@backingInt(regs.RegCodeX64.rbx), reg.reg_code);
    // a part of it alone, and one of an unknown size
    const part = (try expressions.toLocation(.{ .c = &b.c, .unit = 0, .size = 8 }, expression)) orelse return error.NoLocation;
    try testing.expectEqual(.val_bytecode_stream, part.kind);
    try b.expectNone(expression);
}
