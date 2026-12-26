//! Locals of 32-bit functions from the virtual frame, which the frame data
//! places, and Microsoft's from `ebp`: records and frame data made here.

const std = @import("std");
const cv = @import("../../../codeview/__root__.zig");
const model = @import("../../make/model.zig");
const context = @import("../cv2r/context.zig");
const defranges = @import("../cv2r/symbols/defranges.zig");
const locals = @import("../cv2r/symbols/locals.zig");
const walker = @import("../cv2r/symbols/walker.zig");
const params = @import("../cv2r/params.zig");
const frames = @import("../frames.zig");

const testing = std.testing;

/// A function at 0x1000 with a frame record for each step, the last aligning
/// the stack; and one after it that says nothing.
const list = [_]frames.Frame{
    .{ .first = 0x1000, .opl = 0x1040, .frame = .{ .virtual_frame = .{ .offset = -4 } } },
    .{ .first = 0x1003, .opl = 0x1040, .frame = .{ .virtual_frame = .{ .offset = -4 } } },
    .{ .first = 0x100a, .opl = 0x1040, .frame = .{ .virtual_frame = .{ .offset = -12, .alignment = 16 } } },
    .{ .first = 0x1040, .opl = 0x1050, .frame = null },
    .{ .first = 0x1050, .opl = 0x1060, .frame = .{ .virtual_frame = .{ .offset = -4 } } },
};

test "rdi frompdb: the virtual frame of an address" {
    const f: frames.Frames = .{ .list = &list };
    for ([_]struct { u64, ?i32 }{ .{ 0xfff, null }, .{ 0x1000, -12 }, .{ 0x1005, -12 }, .{ 0x103f, -12 }, .{ 0x1044, null }, .{ 0x1050, -4 }, .{ 0x1060, null } }) |x| {
        try testing.expectEqual(x[1], if (f.virtualFrame(x[0])) |v| v.offset else null);
    }
}

const Local = struct { ops: []const u8, numbers: []const i64, loc: model.Location };

/// The one location of a local that `record` gives one.
fn localOf(arena: std.mem.Allocator, kind: u16, data: []const u8) !?Local {
    const p: params.ConvertParams = .{ .sections = &.{.{ .voff = 0x1000 }}, .frames = .{ .list = &list } };
    const c: context.Context = .{ .arena = arena, .p = &p, .arch = .x86 };
    var target: model.Symbol = .{};
    var scope: model.Scope = .{};
    var frameproc = [_]?cv.sym.Frameproc{std.mem.zeroes(cv.sym.Frameproc)};
    // locals from the stack pointer, parameters from the frame pointer
    if (frameproc[0]) |*f| f.flags = 1 << 14 | 2 << 16;
    var w: walker.Walker = undefined;
    w.c = &c;
    w.arena = arena;
    w.stack = .empty;
    try w.push(&scope);
    w.defrange_target = &target;
    w.parts = .empty;
    w.procedure_num = 1;
    w.procedure_base_voff = 0x1000;
    w.frameprocs = .{ .list = &frameproc };
    w.proc_flags = 0;
    w.regrel_idx = 0;
    w.curr_proc_symbol = null;
    const record: cv.Record = .{ .header = .{ .size = @intCast(data.len + 2), .kind = kind }, .data = data, .consumed = data.len + 4 };
    if (kind == @backingInt(cv.SymKind.bprel32)) {
        try locals.bprel32(&w, record);
        const n = scope.locals.first orelse return null;
        target = n.items()[0];
    } else try defranges.defrange(&w, record);
    const case = target.location_cases.first orelse return null;
    var ops: std.ArrayList(u8) = .empty;
    var numbers: std.ArrayList(i64) = .empty;
    var it = case.location.bytecode.first_op;
    while (it) |op| : (it = op.next) {
        try ops.print(arena, "{t} ", .{op.op});
        if (op.op == .const_u8) try numbers.append(arena, @as(i8, @bitCast(@as(u8, @truncate(op.p)))));
    }
    return .{ .ops = ops.items, .numbers = numbers.items, .loc = case.location };
}

fn frameRel(off: i32, at: u32) cv.sym.DefrangeFramepointerRel {
    return .{ .off = off, .range = .{ .off = at, .sec = 1, .len = 0x10 } };
}

test "rdi frompdb: a 32-bit local from the virtual frame" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const kind = @backingInt(cv.SymKind.defrange_framepointer_rel);
    // where the stack is aligned, before the offset is taken
    const aligned = try localOf(arena, kind, std.mem.asBytes(&frameRel(-8, 0x10))) orelse return error.NoLocation;
    try testing.expectEqualStrings("push_cfa const_u8 trunc_signed add const_u8 trunc_signed bit_and const_u8 trunc_signed add ", aligned.ops);
    try testing.expectEqualSlices(i64, &.{ -12, -16, -8 }, aligned.numbers);
    const plain = try localOf(arena, kind, std.mem.asBytes(&frameRel(-8, 0x50))) orelse return error.NoLocation;
    try testing.expectEqualStrings("push_cfa const_u8 trunc_signed add ", plain.ops);
    try testing.expectEqualSlices(i64, &.{-12}, plain.numbers);
    // nothing is said rather than something wrong
    try testing.expectEqual(null, try localOf(arena, kind, std.mem.asBytes(&frameRel(-8, 0x44))));
}

test "rdi frompdb: a 32-bit local from the frame pointer, as Microsoft writes it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const record = std.mem.toBytes(cv.sym.BPRel32{ .off = @bitCast(@as(i32, -20)), .itype = 0x74 }) ++ "x\x00".*;
    const l = try localOf(arena, @backingInt(cv.SymKind.bprel32), &record) orelse return error.NoLocation;
    try testing.expectEqual(.addr_reg_plus_off, l.loc.kind);
    try testing.expectEqual(-20, @as(i64, @bitCast(l.loc.offset)));
}
