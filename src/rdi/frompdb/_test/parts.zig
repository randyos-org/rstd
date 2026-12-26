//! Locals in parts, of 64-bit and 32-bit functions: records and types made
//! here.

const std = @import("std");
const cv = @import("../../../codeview/__root__.zig");
const pdb = @import("../../../pdb/__root__.zig");
const eval = @import("../../eval.zig");
const format = @import("../../format.zig");
const regs = @import("../../regs.zig");
const types = @import("../../types.zig");
const model = @import("../../make/model.zig");
const layout = @import("../../make/type_layout.zig");
const context = @import("../cv2r/context.zig");
const constants = @import("../cv2r/symbols/constants.zig");
const defranges = @import("../cv2r/symbols/defranges.zig");
const parts = @import("../cv2r/symbols/parts.zig");
const walker = @import("../cv2r/symbols/walker.zig");
const params = @import("../cv2r/params.zig");
const frames = @import("../frames.zig");

const testing = std.testing;
const X64Reg = cv.X64Reg;
const Range = model.Rng1U64;

const frame_list = [_]frames.Frame{.{ .first = 0x1000, .opl = 0x1100, .frame = .{ .virtual_frame = .{ .offset = -4 } } }};

/// A local and the records after it.
const Bench = struct {
    arena: std.mem.Allocator,
    p: params.ConvertParams = .{ .sections = &.{.{ .voff = 0x1000 }}, .frames = .{ .list = &frame_list } },
    c: context.Context = undefined,
    w: walker.Walker = undefined,
    symbol: model.Symbol = .{},

    fn init(b: *Bench, arch: format.Arch, ty: *model.Type) void {
        b.c = .{ .arena = b.arena, .p = &b.p, .arch = arch };
        b.symbol.type = ty;
        b.w.c = &b.c;
        b.w.arena = b.arena;
        b.w.defrange_target = &b.symbol;
        b.w.parts = .empty;
    }

    fn record(b: *Bench, kind: cv.SymKind, d: anytype, gaps: []const cv.sym.LvarAddrGap) !void {
        const data = try std.mem.concat(b.arena, u8, &.{ std.mem.asBytes(&d), std.mem.sliceAsBytes(gaps) });
        try defranges.defrange(&b.w, .{ .header = .{ .size = @intCast(data.len + 2), .kind = @backingInt(kind) }, .data = data, .consumed = data.len + 4 });
    }

    /// Bytes from `off` on in `reg`, from `at` for `len`.
    fn inRegister(b: *Bench, reg: X64Reg, off: u32, at: u32, len: u16) !void {
        try b.record(.defrange_subfield_register, cv.sym.DefrangeSubfieldRegister{ .reg = @backingInt(reg), .attribs = 0, .field_offset = off, .range = .{ .off = at, .sec = 1, .len = len } }, &.{});
    }

    /// Bytes from `off` on at `reg` plus `reg_off`.
    fn inMemory(b: *Bench, reg: cv.kinds.Reg, reg_off: i32, off: u16, at: u32, len: u16) !void {
        try b.record(.defrange_register_rel, cv.sym.DefrangeRegisterRel{ .reg = reg, .flags = 1 | off << 4, .reg_off = reg_off, .range = .{ .off = at, .sec = 1, .len = len } }, &.{});
    }

    /// The places of the local, each on a line.
    fn expect(b: *Bench, want: []const u8) !void {
        try parts.finish(b.arena, b.c.arch, b.w.parts.items);
        var out: std.ArrayList(u8) = .empty;
        var it = b.symbol.location_cases.first;
        while (it) |case| : (it = case.next) {
            try out.print(b.arena, "{x}-{x}", .{ case.voff_range.min, case.voff_range.max });
            const loc = case.location;
            switch (loc.kind) {
                .val_reg => try out.print(b.arena, " {t}", .{@as(regs.RegCodeX64, @fromBackingInt(loc.reg_code))}),
                .addr_reg_plus_off => try out.print(b.arena, " [{t}{d:}]", .{ @as(regs.RegCodeX64, @fromBackingInt(loc.reg_code)), @as(i64, @bitCast(loc.offset)) }),
                else => try writeOps(b.arena, &out, loc.bytecode),
            }
            try out.append(b.arena, '\n');
        }
        try testing.expectEqualStrings(want, out.items);
    }
};

/// The operations of pieces: a register's bytes, a constant, a read of
/// memory, `?` for what is not known and `:` with a piece's bytes.
fn writeOps(arena: std.mem.Allocator, out: *std.ArrayList(u8), code: model.EvalBytecode) !void {
    var it = code.first_op;
    while (it) |op| : (it = op.next) switch (op.op) {
        .reg_read => {
            const reg: regs.RegCodeX64 = @fromBackingInt(@as(u8, @truncate(op.p)));
            try out.print(arena, " {t}", .{reg});
            if (op.p >> 16 != 0) try out.print(arena, "+{d}", .{op.p >> 16});
            if (op.next == null or op.next.?.op != .partial_value) try out.print(arena, ".{d}", .{op.p >> 8 & 0xff});
        },
        .const_u8 => try out.print(arena, " {d}", .{@as(i8, @bitCast(@as(u8, @truncate(op.p))))}),
        .trunc_signed => {},
        .add => try out.appendSlice(arena, " +"),
        .push_cfa => try out.appendSlice(arena, " cfa"),
        .mem_read => try out.print(arena, " @{d}", .{op.p}),
        .partial_value => try out.print(arena, ":{d}", .{op.p}),
        .partial_value_bit => {
            try testing.expectEqual(eval.unknown_piece, @as(u32, @truncate(op.p)));
            try out.print(arena, "?:{d}", .{(op.p >> 32) / 8});
        },
        else => try out.print(arena, " {t}", .{op.op}),
    };
}

/// The types of the tests.
const Types = struct {
    arena: std.mem.Allocator,
    int: *model.Type,
    long: *model.Type,
    float: *model.Type,
    double: *model.Type,

    fn init(arena: std.mem.Allocator) !Types {
        return .{ .arena = arena, .int = try scalar(arena, .s32, 4), .long = try scalar(arena, .s64, 8), .float = try scalar(arena, .f32, 4), .double = try scalar(arena, .f64, 8) };
    }

    fn scalar(arena: std.mem.Allocator, kind: types.TypeKind, size: u32) !*model.Type {
        const t = try arena.create(model.Type);
        t.* = .{ .kind = kind, .byte_size = size };
        return t;
    }

    fn bits(t: Types, off: u32, count: u32) !*model.Type {
        const b = try scalar(t.arena, .bitfield, 4);
        b.direct_type = t.int;
        b.off = off;
        b.count = count;
        return b;
    }

    fn record(t: Types, kind: types.TypeKind, size: u32, members: []const struct { u32, *model.Type }) !*model.Type {
        const r = try scalar(t.arena, kind, size);
        const udt = try t.arena.create(model.Udt);
        udt.* = .{ .self_type = r };
        r.udt = udt;
        for (members) |m| {
            const n = try t.arena.create(model.UdtMember);
            n.* = .{ .kind = .data_field, .off = m[0], .type = m[1] };
            if (udt.last_member) |l| l.next = n else udt.first_member = n;
            udt.last_member = n;
        }
        return r;
    }
};

test "rdi frompdb: a local in parts, some of them known" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t: Types = try .init(arena);
    // a long, an int, 4 bytes of nothing, a double
    const node = try t.record(.@"struct", 24, &.{ .{ 0, t.long }, .{ 8, t.int }, .{ 16, t.double } });
    var b: Bench = .{ .arena = arena };
    b.init(.x64, node);
    try b.inRegister(.rcx, 0, 0x10, 0x20);
    try b.inRegister(.eax, 8, 0x18, 0x18);
    try b.inRegister(.xmm1, 16, 0x20, 0x10);
    try b.expect(
        \\1010-1018 rcx:8 0?:4 0:4 0?:8
        \\1018-1020 rcx:8 rax:4 0:4 0?:8
        \\1020-1030 rcx:8 rax:4 0:4 zmm1:8
        \\
    );
    // two parts said to be in one register
    b = .{ .arena = arena };
    b.init(.x64, node);
    try b.inRegister(.rbx, 0, 0x10, 0x20);
    try b.inRegister(.rsi, 16, 0x10, 0x10);
    try b.inRegister(.ebx, 8, 0x20, 0x20);
    try b.expect("1010-1020 rbx:8 0?:4 0:4 rsi:8\n1030-1040 0?:8 rbx:4 0:4 0?:8\n");
    // a part that has the only number at its place is not the whole
    b = .{ .arena = arena };
    b.init(.x64, node);
    try b.inRegister(.edx, 8, 0x10, 0x10);
    try b.expect("1010-1020 0?:8 rdx:4 0:4 0?:8\n");
}

test "rdi frompdb: a part of a local in memory" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t: Types = try .init(arena);
    const pair = try t.record(.@"struct", 16, &.{ .{ 0, t.long }, .{ 8, t.long } });
    const rsp = @backingInt(X64Reg.rsp);
    var b: Bench = .{ .arena = arena };
    b.init(.x64, pair);
    // both where the whole would have them, then the second alone, then
    // the first at another place
    try b.inMemory(rsp, 0x20, 0, 0x10, 0x10);
    try b.inMemory(rsp, 0x28, 8, 0x10, 0x20);
    try b.inMemory(rsp, 0x40, 0, 0x28, 0x08);
    try b.expect(
        \\1010-1020 [rsp32]
        \\1020-1028 0?:8 rsp.8 40 + @8:8
        \\1028-1030 rsp.8 64 + @8:8 rsp.8 40 + @8:8
        \\
    );
}

test "rdi frompdb: parts of a 32-bit local" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t: Types = try .init(arena);
    // a long in two registers, then with a half in memory alone
    var b: Bench = .{ .arena = arena };
    b.init(.x86, t.long);
    try b.inRegister(.eax, 0, 0x10, 0x10);
    try b.inRegister(.edx, 4, 0x10, 0x08);
    try b.inMemory(@backingInt(cv.kinds.AllReg.vframe), -8, 4, 0x18, 0x10);
    try b.expect(
        \\1010-1018 rax:4 rdx:4
        \\1018-1020 rax:4 cfa -12 + @4:4
        \\1020-1028 0?:4 cfa -12 + @4:4
        \\
    );
    // a double is one part, also in memory
    b = .{ .arena = arena };
    b.init(.x86, try t.record(.@"struct", 16, &.{ .{ 0, t.double }, .{ 8, t.double } }));
    try b.inRegister(.xmm0, 0, 0x10, 0x10);
    try b.inMemory(@backingInt(X64Reg.ebp), -16, 8, 0x10, 0x10);
    try b.expect("1010-1020 zmm0:8 rbp.4 -16 + @8:8\n");
}

test "rdi frompdb: a register that has not all of a local, or has it otherwise" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t: Types = try .init(arena);
    const pair = try t.record(.@"struct", 16, &.{ .{ 0, t.long }, .{ 8, t.long } });
    for ([_]struct { format.Arch, X64Reg, *model.Type, []const u8 }{
        .{ .x64, .rcx, t.long, "1010-1020 rcx\n" },
        .{ .x64, .rcx, pair, "" },
        .{ .x86, .eax, t.long, "" },
        .{ .x64, .xmm0, pair, "1010-1020 zmm0\n" },
        // the second byte of a register
        .{ .x64, .ah, try Types.scalar(arena, .u8, 1), "1010-1020 rax+1.1\n" },
        .{ .x86, .st0, t.double, "" },
        .{ .x86, .st0, try Types.scalar(arena, .f80, 16), "1010-1020 st0\n" },
        // no register of RDI's
        .{ .x86, .rcx, t.int, "" },
    }) |x| {
        var b: Bench = .{ .arena = arena };
        b.init(x[0], x[2]);
        try b.record(.defrange_register, cv.sym.DefrangeRegister{ .reg = @backingInt(x[1]), .attribs = 0, .range = .{ .off = 0x10, .sec = 1, .len = 0x10 } }, &.{});
        try b.expect(x[3]);
    }
}

test "rdi frompdb: a constant of a function" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t: Types = try .init(arena);
    const pair = try t.record(.@"struct", 16, &.{ .{ 0, t.long }, .{ 8, t.long } });
    const optimized = cv.sym.ProcFlags.opt_dbg_info;
    for ([_]struct { []const u8, u8, *model.Type, []const u8 }{
        .{ "clang version 22.1.8", optimized, t.int, " 7 noop\n" },
        .{ "clang version 22.1.8", 0, t.int, " 7\n" },
        .{ "Microsoft (R) Optimizing Compiler", optimized, t.int, " 7\n" },
        // the last constant part of it
        .{ "clang version 22.1.8", optimized, pair, "" },
    }) |x| {
        var b: Bench = .{ .arena = arena };
        b.p.comp_units = &.{.{ .sym = .{ .data = "", .sym_align = 4, .info = .{ .compiler_name = x[0] } } }};
        b.init(.x64, x[2]);
        b.w.unit_idx = 0;
        b.w.proc_flags = x[1];
        var scope: model.Scope = .{};
        try constants.inScope(&b.w, &scope, "n", x[2], 7);
        const locals = scope.locals.first orelse return error.NoLocal;
        b.symbol = locals.items()[0];
        try b.expect(if (x[3].len == 0) "" else try std.mem.concat(arena, u8, &.{ "0-ffffffffffffffff", x[3] }));
    }
}

test "rdi make: the numbers of a type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t: Types = try .init(arena);
    const either = try t.record(.@"union", 8, &.{ .{ 0, t.double }, .{ 0, t.int } });
    // 3 bits, 5, 24 of an int, then the union
    const mixed = try t.record(.@"struct", 16, &.{ .{ 0, try t.bits(0, 3) }, .{ 0, try t.bits(3, 5) }, .{ 0, try t.bits(8, 24) }, .{ 8, either } });
    const row = try Types.scalar(arena, .array, 48);
    row.direct_type = mixed;
    row.count = 3;
    for ([_]struct { u64, ?u64 }{ .{ 0, 1 }, .{ 1, 4 }, .{ 2, 4 }, .{ 4, null }, .{ 8, 12 }, .{ 12, 16 }, .{ 16, 17 }, .{ 24, 28 }, .{ 48, null } }) |x| {
        try testing.expectEqual(x[1], if (layout.scalarAt(row, x[0])) |s| s.end else null);
    }
    try testing.expect(layout.isPadding(row, 32, 64));
    try testing.expect(layout.isPadding(row, 160, 192));
    try testing.expect(!layout.isPadding(row, 160, 200));
    try testing.expect(!layout.isPadding(row, 32, 200));
    try testing.expect(layout.isPadding(try Types.scalar(arena, .f80, 16), 80, 128));
}
