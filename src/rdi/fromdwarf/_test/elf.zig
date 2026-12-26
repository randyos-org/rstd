//! An ELF program converted: its functions, lines, variables and frames.

const std = @import("std");
const bins = @import("rstd_test_bins");
const rdi = @import("../../__root__.zig");
const elf = @import("../../../elf/__root__.zig");
const common = @import("common.zig");
const x86_frames = @import("../../../unwind/x86_frames.zig");

const testing = std.testing;
const lookup = rdi.lookup;

fn line(name: []const u8) !u32 {
    var it = std.mem.splitScalar(u8, bins.elf_c_src, '\n');
    var n: u32 = 1;
    while (it.next()) |l| : (n += 1) {
        const at = std.mem.find(u8, l, "mark: ") orelse continue;
        if (std.mem.eql(u8, std.mem.trimEnd(u8, l[at + 6 ..], " \r"), name)) return n;
    }
    return error.NoMark;
}

test "rdi fromdwarf: an ELF program" {
    try testing.expect(try rdi.fromdwarf.hasDwarf(testing.allocator, bins.elf_c_image));
    for ([_]common.dwarf_common.Program{ .{ .image = bins.elf_c_image, .version = 5 }, .{ .image = bins.elf_opt_c_image, .version = 4, .optimized = true } }) |prog| {
        var conv = try common.convert(prog, 1);
        defer conv.deinit();
        const p = &conv.p;
        const f: elf.File = try .init(prog.image);
        const base = (f.range() orelse return error.NoRange).min;
        try testing.expectEqual(rdi.format.Arch.x64, p.element(.top_level_info, 0).arch);

        // by its symbol where the DWARF has no entry
        const start = lookup.procedureFromName(p, "_start");
        const scope = p.element(.scopes, start.root_scope_idx);
        try testing.expectEqual(f.header.entry - base, lookup.firstVoffFromScope(p, scope));

        const sf = conv.sourceFile("elf.c") orelse return error.NoSourceFile;
        const at = lookup.firstVoffFromSourceFileLineNum(p, sf.file, try line("add_sum"));
        try testing.expect(at != 0);

        const globals = p.table(.global_variables);
        const ticks = for (1..@intCast(globals.len)) |i| {
            const g = globals.get(i);
            if (std.mem.eql(u8, p.stringFromIdx(g.name_string_idx), "elf_ticks")) break rdi.location.voff(g.location);
        } else return error.NoSymbol;
        const data = f.sectionNamed(".data") orelse return error.NoSection;
        try testing.expectEqual(5, std.mem.readInt(u32, data.content(prog.image)[@intCast(ticks + base - data.address)..][0..4], .little));

        const table = rdi.frames.table(p);
        const add = table.find(at) orelse return error.NoRule;
        try testing.expectEqual(x86_frames.Cfa.register, add.cfa);
        const reg: x86_frames.Reg64 = if (prog.optimized) .rsp else .rbp;
        try testing.expectEqual(@backingInt(reg), @backingInt(add.reg));
        try testing.expectEqual(@as(i32, if (prog.optimized) 8 else 16), add.offset);
        const first = table.find(f.header.entry - base) orelse return error.NoRule;
        try testing.expectEqual(x86_frames.Cfa.outermost, first.cfa);
    }
}
