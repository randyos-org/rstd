//! Call frame information written by hand as GCC and Clang write it for
//! x86, read into rules.

const std = @import("std");
const frames = @import("../frames.zig");
const x86_frames = @import("../../../unwind/x86_frames.zig");

const testing = std.testing;
const CFA = std.dwarf.CFA;
const OP = std.dwarf.OP;
const Reg = x86_frames.Reg;

const image_base = 0x40_0000;

const Writer = struct {
    out: std.ArrayList(u8) = .empty,
    a: std.mem.Allocator,

    fn entry(w: *Writer, id: u32, body: []const u8) !u32 {
        const at = w.out.items.len;
        try w.int(@intCast(4 + body.len));
        try w.int(id);
        try w.out.appendSlice(w.a, body);
        return @intCast(at);
    }

    fn int(w: *Writer, v: u32) !void {
        try w.out.appendSlice(w.a, std.mem.asBytes(&std.mem.nativeToLittle(u32, v)));
    }
};

fn word(v: u32) [4]u8 {
    return @bitCast(std.mem.nativeToLittle(u32, v));
}

/// The code factor 1, the data factor -4, the return address in column 8; a
/// function begins with it at the stack pointer.
const start = [_]u8{ 1, 0x7c, 8 };
const start_program = [_]u8{ CFA.def_cfa, 4, 4, CFA.offset | 8, 1 };

fn tableOf(a: std.mem.Allocator, section: frames.Section) !x86_frames.Table {
    var spans: std.ArrayList(x86_frames.Span) = .empty;
    try frames.read(a, &spans, section, .x86, image_base);
    var b: x86_frames.Builder = .{};
    try b.fill(a, spans.items);
    return b.table();
}

fn expectRule(t: x86_frames.Table, voff: u64, cfa: x86_frames.Cfa, reg: Reg, offset: i32) !x86_frames.Rule {
    const r = t.find(voff) orelse return error.NoRule;
    try testing.expectEqual(cfa, r.cfa);
    try testing.expectEqual(reg, r.reg);
    try testing.expectEqual(offset, r.offset);
    return r;
}

test "rdi from dwarf: `.debug_frame` of a function without a frame pointer" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var w: Writer = .{ .a = a };
    const cie = try w.entry(0xffffffff, &(.{ 1, 0 } ++ start ++ start_program));
    // push ebx; sub esp, 24; ...; add esp, 24; pop ebx; ret; ... in a branch
    _ = try w.entry(cie, &(word(image_base + 0x1000) ++ word(0x40) ++ .{
        CFA.advance_loc | 1, CFA.def_cfa_offset, 8,                   CFA.offset | 3,      2,
        CFA.advance_loc | 3, CFA.def_cfa_offset, 32,                  CFA.remember_state,  CFA.advance_loc1,
        0x20,                CFA.def_cfa_offset, 8,                   CFA.advance_loc | 1, CFA.restore | 3,
        CFA.def_cfa_offset,  4,                  CFA.advance_loc | 1, CFA.restore_state,
    }));
    const t = try tableOf(a, .{ .data = w.out.items, .kind = .debug_frame });
    const ebx = x86_frames.keptIndex(.ebx) orelse return error.NotKept;
    const bit = @as(u8, 1) << @intCast(ebx);
    try testing.expectEqual(null, t.find(0xfff));
    try testing.expectEqual(0, (try expectRule(t, 0x1000, .register, .esp, 4)).saved);
    var r = try expectRule(t, 0x1001, .register, .esp, 8);
    try testing.expectEqual(bit, r.saved);
    try testing.expectEqual(-8, r.at[ebx]);
    _ = try expectRule(t, 0x1010, .register, .esp, 32);
    _ = try expectRule(t, 0x1024, .register, .esp, 8);
    try testing.expectEqual(0, (try expectRule(t, 0x1025, .register, .esp, 4)).saved);
    r = try expectRule(t, 0x1026, .register, .esp, 32);
    try testing.expectEqual(bit, r.saved);
    _ = try expectRule(t, 0x103f, .register, .esp, 32);
    try testing.expectEqual(null, t.find(0x1040));
}

test "rdi from dwarf: `.eh_frame` of a function that aligns its stack" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const vaddr = image_base + 0x5000;
    var w: Writer = .{ .a = a };
    // pointers of four signed bytes from where they are
    _ = try w.entry(0, &(.{ 1, 'z', 'R', 0 } ++ start ++ .{ 1, 0x1b } ++ start_program));
    const fde: u32 = @intCast(w.out.items.len);
    const pc = @as(u32, image_base + 0x1000) -% (vaddr + fde + 8);
    // GCC's `main`: lea ecx, [esp+4]; and esp, -16; push [ecx-4]; push ebp;
    // mov ebp, esp; push ecx
    _ = try w.entry(fde + 4, &(word(pc) ++ word(0x40) ++ .{
        0,                   CFA.advance_loc | 4, CFA.def_cfa,            1, 0,
        CFA.advance_loc | 7, CFA.expression,      5,                      2, OP.breg5,
        0,                   CFA.advance_loc | 3, CFA.def_cfa_expression, 3, OP.breg5,
        0x7c,                OP.deref,
    }));
    try w.int(0);
    const t = try tableOf(a, .{ .data = w.out.items, .vaddr = vaddr, .kind = .eh_frame });
    const ebp = x86_frames.keptIndex(.ebp) orelse return error.NotKept;
    const bit = @as(u8, 1) << @intCast(ebp);
    _ = try expectRule(t, 0x1000, .register, .esp, 4);
    _ = try expectRule(t, 0x1004, .register, .ecx, 0);
    // the place is from another register than the CFA
    try testing.expectEqual(0, (try expectRule(t, 0x100b, .register, .ecx, 0)).saved);
    const r = try expectRule(t, 0x100e, .memory, .ebp, -4);
    try testing.expectEqual(bit, r.saved);
    try testing.expectEqual(bit, r.by_register);
    try testing.expectEqual(0, r.at[ebp]);
}

test "rdi from dwarf: broken call frame information gives what reads" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var w: Writer = .{ .a = a };
    const cie = try w.entry(0xffffffff, &(.{ 1, 0 } ++ start ++ start_program));
    // no such CIE, an unknown instruction, a state never remembered
    _ = try w.entry(0x700, &(word(image_base + 0x2000) ++ word(0x10)));
    _ = try w.entry(cie, &(word(image_base + 0x3000) ++ word(0x10) ++ .{0x3f}));
    _ = try w.entry(cie, &(word(image_base + 0x4000) ++ word(0x10) ++ .{CFA.restore_state}));
    _ = try w.entry(cie, &(word(image_base + 0x1000) ++ word(0x10)));
    const whole = try tableOf(a, .{ .data = w.out.items, .kind = .debug_frame });
    try testing.expectEqual(2, whole.rowCount());
    _ = try expectRule(whole, 0x1000, .register, .esp, 4);
    for (0..w.out.items.len) |n| _ = try tableOf(a, .{ .data = w.out.items[0..n], .kind = .debug_frame });
}
