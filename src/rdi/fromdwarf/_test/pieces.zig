//! Values in pieces and of types the expression names, by hand-made
//! examples over the test program's types.

const std = @import("std");
const dwarf = @import("../../../dwarf/__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const eval = @import("../../eval.zig");
const regs = @import("../../regs.zig");
const model = @import("../../make/model.zig");
const context = @import("../context.zig");
const expressions = @import("../expressions.zig");
const layout = @import("../../make/type_layout.zig");
const type_table = @import("../types/table.zig");
const udts = @import("../types/udts.zig");
const units = @import("../units.zig");
const common = @import("common.zig");

const testing = std.testing;
const EvalOp = eval.EvalOp;
const RegCode = regs.RegCodeX64;
const TAG = std.dwarf.TAG;

const u = 1 | 8 << 8;
const s = 2 | 8 << 8;
const double = 4 | 8 << 8;

const Step = struct { EvalOp, u64 };

/// The DWARF 5 program with its types made.
const Bench = struct {
    opened: common.dwarf_common.Opened,
    info: pe.BinInfo,
    params: @import("../driver.zig").Params,
    c: context.Context,

    fn init(b: *Bench) !void {
        const image = common.programs[1].image;
        try b.opened.init(image);
        errdefer b.opened.deinit();
        b.info = try .init(b.opened.arena(), image);
        b.params = .{ .exe_data = image };
        b.c = .{ .arena = b.opened.arena(), .p = &b.params, .info = &b.info, .f = &b.opened.file };
        try units.build(&b.c);
        try type_table.build(&b.c);
        try udts.build(&b.c);
    }

    fn typeOf(b: *Bench, tag: u64, name: []const u8) !*const model.Type {
        const r = common.dwarf_common.entry(&b.opened.file, tag, name) orelse return error.NoEntry;
        return try type_table.fromRef(&b.c, r) orelse error.NoType;
    }

    /// `code` with each `$` replaced by the offset of the base type `name`.
    fn typed(b: *Bench, code: []const u8, name: []const u8) ![]const u8 {
        const f = &b.opened.file;
        const r = common.dwarf_common.entry(f, TAG.base_type, name) orelse return error.NoEntry;
        var out: std.ArrayList(u8) = .empty;
        for (code) |c| if (c == '$') {
            var off = f.units[r.unit].dies[r.die].off - f.units[r.unit].header.off;
            while (off >= 0x80) : (off >>= 7) try out.append(b.c.arena, @intCast(off & 0x7f | 0x80));
            try out.append(b.c.arena, @intCast(off));
        } else try out.append(b.c.arena, c);
        return out.items;
    }

    fn at(b: *Bench, ty: ?*const model.Type, size: u32, expression: []const u8) !?model.Location {
        // the unit of the program's own types
        const r = common.dwarf_common.entry(&b.opened.file, TAG.structure_type, "node") orelse return error.NoEntry;
        return expressions.toLocation(.{ .c = &b.c, .unit = r.unit, .size = size, .type = ty }, expression);
    }

    fn expectValue(b: *Bench, ty: ?*const model.Type, size: u32, expression: []const u8, want: []const Step) !void {
        const loc = try b.at(ty, size, expression) orelse return error.NoLocation;
        try testing.expectEqual(.val_bytecode_stream, loc.kind);
        var op = loc.bytecode.first_op;
        for (want) |w| {
            const o = op orelse return error.TooFewOps;
            try testing.expectEqual(w[0], o.op);
            try testing.expectEqual(w[1], o.p);
            op = o.next;
        }
        try testing.expectEqual(null, op);
    }
};

/// A piece of `bytes` bytes that is not known, after its 0.
fn unknown(bytes: u64) Step {
    return .{ .partial_value_bit, bytes * 8 << 32 | eval.unknown_piece };
}

fn reg(code: RegCode, size: u8) u64 {
    return eval.encodeRegReadParam(@backingInt(code), size, 0);
}

test "rdi fromdwarf: a value in pieces" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // reg3 2 bytes, reg1 4 bytes
    try b.expectValue(null, 6, "\x53\x93\x02\x51\x93\x04", &.{ .{ .reg_read, reg(.rbx, 2) }, .{ .partial_value, 2 }, .{ .reg_read, reg(.rdx, 4) }, .{ .partial_value, 4 } });
    // xmm0 16 bytes, memory at rbp + 8 8 bytes, a constant
    try b.expectValue(null, 28, "\x61\x93\x10\x76\x08\x93\x08\x37\x9f\x93\x04", &.{
        .{ .reg_read, reg(.zmm0, 16) }, .{ .partial_value, 16 },
        .{ .reg_read, reg(.rbp, 8) },   .{ .const_u8, 8 },
        .{ .trunc_signed, 8 },          .{ .add, u },
        .{ .mem_read, 8 },              .{ .partial_value, 8 },
        .{ .const_u8, 7 },              .{ .partial_value, 4 },
    });
    // 3 bits of rax from bit 5 on, then 13 of rdx
    try b.expectValue(null, 2, "\x50\x9d\x03\x05\x51\x9d\x0d\x00", &.{ .{ .reg_read, reg(.rax, 1) }, .{ .partial_value_bit, 3 << 32 | 5 }, .{ .reg_read, reg(.rdx, 2) }, .{ .partial_value_bit, 13 << 32 } });
    // implicit bytes, more than a constant has
    try b.expectValue(null, 12, "\x9e\x0a\x01\x00\x00\x00\x00\x00\x00\x00\x02\x00\x93\x0a\x33\x9f\x93\x02", &.{
        .{ .const_u8, 1 }, .{ .partial_value, 8 }, .{ .const_u8, 2 }, .{ .partial_value, 2 }, .{ .const_u8, 3 }, .{ .partial_value, 2 },
    });
}

test "rdi fromdwarf: a value whose pieces are not all known" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    const eax: [2]Step = .{ .{ .reg_read, reg(.rax, 4) }, .{ .partial_value, 4 } };
    const zero: Step = .{ .const_u8, 0 };
    // a piece that is nowhere, too few
    try b.expectValue(null, 8, "\x50\x93\x04\x93\x04", &(eax ++ .{ zero, unknown(4) }));
    try b.expectValue(null, 8, "\x50\x93\x04", &(eax ++ .{ zero, unknown(4) }));
    // one that cannot be computed, a register's of a frame not known
    try b.expectValue(null, 12, "\x90\x3f\x93\x08\x50\x93\x04", &(.{ zero, unknown(8) } ++ eax));
    // two pieces said to be in one register, beside one in another
    try b.expectValue(null, 24, "\x50\x93\x08\x53\x93\x08\x50\x93\x08", &.{
        zero, unknown(8), .{ .reg_read, reg(.rbx, 8) }, .{ .partial_value, 8 }, zero, unknown(8),
    });
    // more than a value holds
    try b.expectValue(null, 72, "\x76\x00\x93\x40\x50\x93\x08", &.{
        .{ .reg_read, reg(.rbp, 8) }, .{ .mem_read, 64 }, .{ .partial_value, 64 },
    });
    // a rest, nothing known, a branch
    for ([_]struct { u32, []const u8 }{
        .{ 8, "\x50\x93\x04\x51" },
        .{ 16, "\x50\x93\x10\x93\x00" },
        .{ 8, "\x31\x28\x00\x00\x50\x93\x08" },
    }) |w| try testing.expectEqual(null, try b.at(null, w[0], w[1]));
}

test "rdi fromdwarf: a value of fewer bytes than its variable" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // a register, a constant, bytes
    for ([_][]const u8{ "\x50", "\x35\x9f", "\x9e\x02\x01\x02" }) |x| {
        try testing.expectEqual(null, try b.at(null, 16, x));
    }
    try testing.expectEqual(.val_reg, (try b.at(null, 16, "\x61") orelse return error.NoLocation).kind);
}

test "rdi fromdwarf: a piece that is padding" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    const node = try b.typeOf(TAG.typedef, "node_t");
    // a pointer, an int, 4 bytes of nothing, a double
    try testing.expectEqual(@as(u32, 24), node.byte_size);
    try testing.expect(layout.isPadding(node, 96, 128));
    try testing.expect(layout.isPadding(node, 192, 256));
    for ([_][2]u64{ .{ 0, 8 }, .{ 88, 100 }, .{ 96, 129 }, .{ 184, 192 } }) |r| try testing.expect(!layout.isPadding(node, r[0], r[1]));
    const flags = try b.typeOf(TAG.structure_type, "flags");
    try testing.expect(layout.isPadding(flags, 15, 16));
    try testing.expect(!layout.isPadding(flags, 14, 16));
    try testing.expect(!layout.isPadding(null, 0, 8));

    try b.expectValue(node, 24, "\x53\x93\x08\x50\x93\x04\x93\x04\x61\x93\x08", &.{
        .{ .reg_read, reg(.rbx, 8) }, .{ .partial_value, 8 }, .{ .reg_read, reg(.rax, 4) },  .{ .partial_value, 4 },
        .{ .const_u8, 0 },            .{ .partial_value, 4 }, .{ .reg_read, reg(.zmm0, 8) }, .{ .partial_value, 8 },
    });
    // the int is nowhere
    try b.expectValue(node, 24, "\x53\x93\x08\x93\x08\x61\x93\x08", &.{
        .{ .reg_read, reg(.rbx, 8) },  .{ .partial_value, 8 }, .{ .const_u8, 0 },
        unknown(4),                    .{ .const_u8, 0 },      .{ .partial_value, 4 },
        .{ .reg_read, reg(.zmm0, 8) }, .{ .partial_value, 8 },
    });
}

test "rdi fromdwarf: values of the types an expression names" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // xmm0 as a double, times the constant 2.0
    const two = "\xa4$\x08\x00\x00\x00\x00\x00\x00\x00\x40";
    try b.expectValue(null, 8, try b.typed("\xa5\x11$" ++ two ++ "\x1e\x9f", "double"), &.{ .{ .reg_read, reg(.zmm0, 8) }, .{ .const_u64, @bitCast(@as(f64, 2)) }, .{ .mul, double } });
    // eax as an int is negative where its top bit is set; as a double
    const as_int = try b.typed("\xa5\x00$", "int");
    const as_double = try b.typed("\xa8$\x9f", "double");
    try b.expectValue(null, 8, try std.mem.concat(b.c.arena, u8, &.{ as_int, as_double }), &.{ .{ .reg_read, reg(.rax, 4) }, .{ .trunc_signed, 32 }, .{ .convert, 2 | 4 << 8 } });
    // an int's sum wraps at 32 bits, and its division is signed
    try b.expectValue(null, 4, try b.typed("\xa5\x00$\x12\x22\x12\x1b\x9f", "int"), &.{
        .{ .reg_read, reg(.rax, 4) }, .{ .trunc_signed, 32 }, .{ .pick, 0 }, .{ .add, s },
        .{ .trunc_signed, 32 },       .{ .pick, 0 },          .{ .div, s },  .{ .trunc_signed, 32 },
    });
    // back to an address's integer
    try b.expectValue(null, 8, try b.typed("\xa5\x11$\xa8\x00\x9f", "double"), &.{ .{ .reg_read, reg(.zmm0, 8) }, .{ .convert, 4 | 2 << 8 } });
}

test "rdi fromdwarf: values of types without the operation" {
    var b: Bench = undefined;
    try b.init();
    defer b.opened.deinit();
    // equality and bits of doubles, a double as an address, one with an
    // integer, a generic value as a double
    for ([_][]const u8{ "\xa5\x11$\x12\x29\x9f", "\xa5\x11$\x20\x9f", "\xa5\x11$", "\xa5\x11$\x31\x22\x9f", "\x31\xa8$\x9f" }) |x| {
        try testing.expectEqual(null, try b.at(null, 8, try b.typed(x, "double")));
    }
    // no base type
    const f = &b.opened.file;
    const r = common.dwarf_common.entry(f, TAG.structure_type, "node") orelse return error.NoEntry;
    try testing.expectEqual(null, @import("../values.zig").kindAt(f, r.unit, f.units[r.unit].dies[r.die].off - f.units[r.unit].header.off));
}
