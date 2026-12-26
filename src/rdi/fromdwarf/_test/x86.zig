//! 32-bit programs: registers, addresses and values of 32 bits, and what
//! their linker calls a function.

const std = @import("std");
const bins = @import("rstd_test_bins");
const rdi = @import("../../__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const eval = @import("../../eval.zig");
const context = @import("../context.zig");
const expressions = @import("../expressions.zig");
const functions = @import("../functions.zig");
const common = @import("common.zig");

const testing = std.testing;
const lookup = rdi.lookup;
const location = rdi.location;
const Code = rdi.regs.RegCodeX64;
const EvalOp = eval.EvalOp;
const Parsed = rdi.Parsed;

const programs = [_]common.dwarf_common.Program{
    .{ .image = bins.dwarf4_c_x86_image, .version = 4 },
    .{ .image = bins.dwarf5_opt_c_x86_image, .version = 5, .optimized = true },
};

/// The local `name` in scope `scope_idx` or a scope in it.
fn localIn(p: *const Parsed, scope_idx: u32, name: []const u8) ?rdi.format.Symbol {
    const s = p.element(.scopes, scope_idx);
    const locals = p.table(.local_variables).sub(s.local_first, s.local_count);
    for (0..@intCast(locals.len)) |i| {
        const l = locals.get(i);
        if (std.mem.eql(u8, p.stringFromIdx(l.name_string_idx), name)) return l;
    }
    var child = s.first_child_scope_idx;
    while (child != 0) : (child = p.element(.scopes, child).next_sibling_scope_idx) {
        if (localIn(p, child, name)) |l| return l;
    }
    return null;
}

test "rdi fromdwarf: a 32-bit program's variables" {
    for (programs) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        try testing.expectEqual(rdi.format.Arch.x86, p.element(.top_level_info, 0).arch);
        const sf = conv.sourceFile("dwarf.c") orelse return error.NoSourceFile;
        try testing.expect(lookup.firstVoffFromSourceFileLineNum(p, sf.file, common.markLine("add_sum")) != 0);

        const main = lookup.procedureFromName(p, "main");
        const argv = localIn(p, main.root_scope_idx, "argv") orelse return error.NoLocal;
        const ty = p.element(.type_nodes, argv.type_idx);
        try testing.expectEqual(rdi.types.TypeKind.ptr, ty.kind);
        try testing.expectEqual(@as(u32, 4), ty.byte_size);
        if (!prog.optimized) {
            // from the frame pointer, above the return address
            try testing.expectEqual(location.LocationKind.addr_reg_plus_off, location.kind(argv.location));
            try testing.expectEqual(@backingInt(Code.rbp), location.regCode(argv.location));
        }

        const globals = p.table(.global_variables);
        const counter = for (1..@intCast(globals.len)) |i| {
            const g = globals.get(i);
            if (std.mem.eql(u8, p.stringFromIdx(g.name_string_idx), "dw_counter")) break g;
        } else return error.NoSymbol;
        try testing.expectEqual(@as(u32, 7), try common.imageInt(prog.image, location.voff(counter.location)));
        const threads = p.table(.thread_variables);
        const tls = for (1..@intCast(threads.len)) |i| {
            const g = threads.get(i);
            if (std.mem.eql(u8, p.stringFromIdx(g.name_string_idx), "dw_tls")) break g;
        } else return error.NoSymbol;
        try testing.expectEqual(@as(u32, 3), try common.imageTlsInt(prog.image, location.toff(tls.location)));
    }
}

test "rdi fromdwarf: expressions of a 32-bit program" {
    var opened: common.dwarf_common.Opened = undefined;
    try opened.init(programs[0].image);
    defer opened.deinit();
    const info: pe.BinInfo = try .init(opened.arena(), programs[0].image);
    var c: context.Context = .{ .arena = opened.arena(), .p = undefined, .info = &info, .f = &opened.file };
    const env: expressions.Env = .{ .c = &c, .unit = 0, .frame = .cfa };

    // its registers are in another order: DW_OP_reg1 is ecx, reg5 ebp,
    // reg21 xmm0, and reg16 none
    for ([_]struct { []const u8, ?Code }{ .{ "\x51", .rcx }, .{ "\x55", .rbp }, .{ "\x65", .zmm0 }, .{ "\x60", null } }) |x| {
        const loc = try expressions.toLocation(env, x[0]);
        if (x[1]) |code| {
            try testing.expectEqual(@backingInt(code), (loc orelse return error.NoLocation).reg_code);
        } else try testing.expectEqual(null, loc);
    }

    const uint = 1 | 8 << 8;
    const sint = 2 | 8 << 8;
    const read = eval.encodeRegReadParam(@backingInt(Code.rbp), 4, 0);
    const Step = struct { EvalOp, u64 };
    for ([_]struct { []const u8, []const Step }{
        // breg5 8, deref, stack_value
        .{ "\x75\x08\x06\x9f", &.{ .{ .reg_read, read }, .{ .const_u8, 8 }, .{ .trunc_signed, 8 }, .{ .add, uint }, .{ .trunc, 32 }, .{ .mem_read, 4 } } },
        // const1s -1, lit2, div, stack_value: the quotient has a sign
        .{ "\x09\xff\x32\x1b\x9f", &.{ .{ .const_u8, @bitCast(@as(i64, -1)) }, .{ .trunc_signed, 8 }, .{ .trunc, 32 }, .{ .const_u8, 2 }, .{ .trunc_signed, 32 }, .{ .swap, 0 }, .{ .trunc_signed, 32 }, .{ .swap, 0 }, .{ .div, sint }, .{ .trunc, 32 } } },
    }) |x| {
        const loc = try expressions.toLocation(env, x[0]) orelse return error.NoLocation;
        var op = loc.bytecode.first_op;
        for (x[1]) |w| {
            const o = op orelse return error.TooFewOps;
            try testing.expectEqual(w[0], o.op);
            try testing.expectEqual(w[1], o.p);
            op = o.next;
        }
        try testing.expectEqual(null, op);
    }
}

test "rdi fromdwarf: a 32-bit function's name without the linker's additions" {
    for ([_][2][]const u8{
        .{ "_main", "main" },          .{ "_Sleep@4", "Sleep" }, .{ "@fast@8", "fast" }, .{ "__start", "_start" },
        .{ "?f@@YAHXZ", "?f@@YAHXZ" }, .{ "_a@b", "_a@b" },      .{ "plain", "plain" },  .{ "_", "_" },
    }) |x| try testing.expectEqualStrings(x[1], functions.undecorated(x[0]));
}
