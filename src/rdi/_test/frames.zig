//! The table of x86 frames: made with the others, packed, found again and
//! dumped, and left out of a file that has none; and that of real programs.

const std = @import("std");
const bins = @import("rstd_test_bins");
const rdi = @import("../__root__.zig");
const frames = @import("../frames.zig");
const x86_frames = @import("../../unwind/x86_frames.zig");
const sample = @import("../make/_test/sample.zig");

const testing = std.testing;
const make = rdi.make;

test "rdi frames: made, packed, found and dumped" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var saves: x86_frames.Rule = .{ .cfa = .search, .offset = 12 };
    saves.save(x86_frames.keptIndex(.ebp) orelse return error.NotKept, -8, false);
    var spans = [_]x86_frames.Span{
        .{ .first = 0x1000, .opl = 0x1020, .rule = .{ .cfa = .register, .reg = .ebp, .offset = 8 } },
        .{ .first = 0x1008, .opl = 0x1020, .rule = saves },
    };
    var b: x86_frames.Builder = .{};
    try b.fill(arena, &spans);
    for ([_]bool{ false, true }) |packed_| {
        var s = try sample.build(arena);
        s.params.frames = b.table();
        s.params.top_level_info.arch = .x86;
        var results = try make.bake(arena, &s.params, 1);
        if (packed_) results.section_bundle = try make.compress(arena, &results.section_bundle, .lzb, 1);
        const parsed = try rdi.parse(try make.fileBytes(arena, &results.section_bundle));
        const p = try rdi.parse(try parsed.decompressAlloc(arena));
        const t = frames.table(&p);
        try testing.expectEqual(3, t.rowCount());
        try testing.expectEqual(null, t.find(0xfff));
        try testing.expectEqual(x86_frames.Cfa.register, (t.find(0x1007) orelse return error.NoRule).cfa);
        try testing.expectEqualDeep(saves, t.find(0x101f) orelse return error.NoRule);
        try testing.expectEqual(null, t.find(0x1020));
        // no call sites, whose section before it is empty
        try testing.expectEqual(0, rdi.call_sites.Table.init(&p).sites.len);

        var out: std.Io.Writer.Allocating = .init(arena);
        try rdi.dump(arena, &out.writer, &p, rdi.DumpSubset.frames.flag());
        try testing.expect(std.mem.find(u8, out.written(), "  0x00001000: cfa ebp+8\n  0x00001008: cfa searched from esp+12, ebp [cfa-8]\n  0x00001020: none\n") != null);
    }
    var s = try sample.build(arena);
    const plain = try rdi.parse(try make.fileBytes(arena, &(try make.bake(arena, &s.params, 1)).section_bundle));
    try testing.expectEqual(0, frames.table(&plain).rowCount());
}

/// The rule in the middle of the function `name`.
fn ruleIn(p: *const rdi.Parsed, name: []const u8) !x86_frames.Rule {
    const proc = p.procedureFromName(name);
    const first = p.firstVoffFromProcedure(proc);
    if (first == 0) return error.NoProcedure;
    // past the longest prologue, before any end
    return frames.table(p).find(first + 24) orelse error.NoRule;
}

test "rdi frames: of 32-bit programs with a PDB and with DWARF" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ebp = x86_frames.keptIndex(.ebp) orelse return error.NotKept;
    const with_pdb = try rdi.parse(try rdi.frompdb.toFile(arena, .{ .pdb_data = bins.prog_c_x86_pdb, .exe_data = bins.prog_c_x86_image }));
    const with_dwarf = try rdi.parse(try rdi.fromdwarf.toFile(arena, .{ .exe_data = bins.dwarf4_c_x86_image }));
    for ([_]*const rdi.Parsed{ &with_pdb, &with_dwarf }) |p| {
        const r = try ruleIn(p, "main");
        try testing.expectEqual(x86_frames.Cfa.register, r.cfa);
        try testing.expectEqual(x86_frames.Reg.ebp, r.reg);
        try testing.expectEqual(8, r.offset);
        try testing.expect(r.saved & @as(u8, 1) << @intCast(ebp) != 0);
        try testing.expectEqual(-8, r.at[ebp]);
    }
}
