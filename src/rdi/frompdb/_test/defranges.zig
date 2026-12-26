//! DEFRANGE_REGISTER_REL_INDIR, which no compiler of the test programs
//! writes: its bytes made here.

const std = @import("std");
const cv = @import("../../../codeview/__root__.zig");
const rdi = @import("../../__root__.zig");
const model = @import("../../make/model.zig");
const params = @import("../cv2r/params.zig");
const context = @import("../cv2r/context.zig");
const defranges = @import("../cv2r/symbols/defranges.zig");
const walker = @import("../cv2r/symbols/walker.zig");

const testing = std.testing;
const Indir = cv.sym.DefrangeRegisterRelIndir;

/// The cases a record of `d` and `gaps` gives a local.
fn casesOf(arena: std.mem.Allocator, d: Indir, gaps: []const cv.sym.LvarAddrGap) !model.LocationCaseList {
    const p: params.ConvertParams = .{ .sections = &.{.{ .voff = 0x1000 }} };
    const c: context.Context = .{ .arena = arena, .p = &p, .arch = .x64 };
    var local: model.Symbol = .{};
    var w: walker.Walker = undefined;
    w.c = &c;
    w.arena = arena;
    w.defrange_target = &local;
    w.parts = .empty;
    const data = try std.mem.concat(arena, u8, &.{ std.mem.asBytes(&d), std.mem.sliceAsBytes(gaps) });
    try defranges.defrange(&w, .{ .header = .{ .size = @intCast(data.len + 2), .kind = 0x1177 }, .data = data, .consumed = data.len + 4 });
    return local.location_cases;
}

test "rdi frompdb: a local whose address is at a register's offset" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(20, @sizeOf(Indir));
    const rsp: cv.kinds.Reg = 335;
    const d: Indir = .{ .reg = rsp, .flags = 0, .reg_off = 0x28, .udt_off = 0, .range = .{ .off = 0x10, .sec = 1, .len = 0x40 } };

    // the address alone, with a gap
    const cases = try casesOf(arena, d, &.{.{ .off = 0x8, .len = 0x10 }});
    try testing.expectEqual(2, cases.count);
    const first = cases.first orelse return error.NoCase;
    const last = cases.last orelse return error.NoCase;
    try testing.expectEqual(model.Rng1U64{ .min = 0x1010, .max = 0x1018 }, first.voff_range);
    try testing.expectEqual(model.Rng1U64{ .min = 0x1028, .max = 0x1050 }, last.voff_range);
    try testing.expectEqual(rdi.location.LocationKind.addr_addr_reg_plus_off, first.location.kind);
    try testing.expectEqual(@backingInt(rdi.regs.RegCodeX64.rsp), first.location.reg_code);
    try testing.expectEqual(0x28, first.location.offset);

    // an offset from it: read the register, add, read memory, add
    var member = d;
    member.udt_off = -8;
    const one = (try casesOf(arena, member, &.{})).first orelse return error.NoCase;
    try testing.expectEqual(rdi.location.LocationKind.addr_bytecode_stream, one.location.kind);
    var ops: std.ArrayList(u8) = .empty;
    var it = one.location.bytecode.first_op;
    while (it) |op| : (it = op.next) try ops.print(arena, "{t} ", .{op.op});
    try testing.expectEqualStrings("reg_read const_u8 trunc_signed add mem_read const_u8 trunc_signed add ", ops.items);

    // a part of a larger local
    var part = d;
    part.flags = 1 | 8 << 4;
    try testing.expectEqual(0, (try casesOf(arena, part, &.{})).count);
}
