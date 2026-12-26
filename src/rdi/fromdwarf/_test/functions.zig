//! Functions named by the image's symbol table. Zig's linker writes none,
//! so the tests add one to a program, as the linkers for MinGW do.

const std = @import("std");
const rdi = @import("../../__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const functions = @import("../functions.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;
const lookup = rdi.lookup;

const Named = struct { name: []const u8, voff: u64, type: u16 = 0x20 };

/// `image` with a symbol table of `named`, each name in its string table.
fn withSymbols(arena: std.mem.Allocator, image: []const u8, named: []const Named) ![]u8 {
    const info: pe.BinInfo = try .init(arena, image);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, image);
    // the section names are in the table that is there
    var strings: std.ArrayList(u8) = .empty;
    try strings.appendSlice(arena, info.string_table_range.of(image));
    for (named) |n| {
        const section = pe.coff.sectionFromVoff(info.sections, n.voff) orelse return error.NoSection;
        var record: [18]u8 = @splat(0);
        std.mem.writeInt(u32, record[4..8], @intCast(strings.items.len), .little);
        std.mem.writeInt(u32, record[8..12], @intCast(n.voff - info.sections[section].virtual_address), .little);
        std.mem.writeInt(i16, record[12..14], @intCast(section + 1), .little);
        std.mem.writeInt(u16, record[14..16], n.type, .little);
        record[16] = @backingInt(std.coff.StorageClass.EXTERNAL);
        try out.appendSlice(arena, &record);
        try strings.appendSlice(arena, n.name);
        try strings.append(arena, 0);
    }
    try out.appendSlice(arena, strings.items);
    // the file header after the signature: the table's offset and count
    const header = std.mem.readInt(u32, image[0x3c..0x40], .little) + 4;
    std.mem.writeInt(u32, out.items[header + 8 ..][0..4], @intCast(image.len), .little);
    std.mem.writeInt(u32, out.items[header + 12 ..][0..4], @intCast(named.len), .little);
    return out.items;
}

test "rdi fromdwarf: the functions of the image's symbol table" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const prog = common.programs[1];
    const info: pe.BinInfo = try .init(arena, prog.image);
    var plain = try common.convert(prog, 1);
    defer plain.deinit();
    const scope = plain.p.element(.scopes, lookup.procedureFromName(&plain.p, "dw_add").root_scope_idx);
    const add = plain.p.element(.scope_voff_data, scope.voff_range_first);
    try testing.expectEqual(@as(u32, 0), plain.p.procedureFromVoff(info.entry_point).root_scope_idx);

    var changed = prog;
    changed.image = try withSymbols(arena, prog.image, &.{
        .{ .name = "start_of_all", .voff = info.entry_point },
        .{ .name = "second_name", .voff = info.entry_point },
        .{ .name = "add_by_another_name", .voff = add },
        .{ .name = "no_function", .voff = info.entry_point + 1, .type = 0 },
        .{ .name = "in_the_data", .voff = info.sections[1].virtual_address },
    });
    var conv = try common.convert(changed, 1);
    defer conv.deinit();
    const p = &conv.p;
    const start = p.procedureFromVoff(info.entry_point);
    try testing.expectEqualStrings("start_of_all", p.stringFromIdx(start.name_string_idx));
    try testing.expectEqual(start.root_scope_idx, lookup.procedureFromName(p, "start_of_all").root_scope_idx);
    // its code is what the function table says
    const pdata = try info.directory(prog.image, .exceptions);
    const entry = pe.pdata.entry(pdata, (pe.pdata.offFromVoff(pdata, info.entry_point) orelse return error.NoEntry) / @sizeOf(pe.format.IntelPdata)) orelse return error.NoEntry;
    const own = p.element(.scopes, start.root_scope_idx);
    try testing.expectEqual(@as(u32, 2), own.voff_range_opl - own.voff_range_first);
    try testing.expectEqual(@as(u64, entry.voff_one_past_last), p.element(.scope_voff_data, own.voff_range_first + 1));
    // what has debug information keeps it
    try testing.expectEqualStrings("dw_add", p.stringFromIdx(p.procedureFromVoff(add).name_string_idx));
    for ([_][]const u8{ "second_name", "add_by_another_name", "no_function", "in_the_data" }) |name| {
        try testing.expectEqual(@as(u32, 0), lookup.procedureFromName(p, name).root_scope_idx);
    }
}

test "rdi fromdwarf: a function's name by its start" {
    const all = [_]functions.Function{ .{ .voff = 16, .name = "a", .link_name = "a" }, .{ .voff = 32, .name = "b", .link_name = "b" } };
    try testing.expectEqualStrings("b", functions.nameAt(&all, 32));
    try testing.expectEqualStrings("", functions.nameAt(&all, 17));
}

test "pe: a symbol table's names, and one cut short" {
    const records = "short\x00\x00\x00" ++ "\x10\x00\x00\x00" ++ "\x01\x00" ++ "\x20\x00" ++ "\x02\x01" ++
        "AUXILIARY RECORD !" ++
        "\x00\x00\x00\x00\x04\x00\x00\x00" ++ "\x20\x00\x00\x00" ++ "\xff\xff" ++ "\x00\x00" ++ "\x03\x00" ++ "cut";
    var it: pe.symbols.Iterator = .{ .records = records, .strings = "\x10\x00\x00\x00a_long_name\x00" };
    const a = it.next() orelse return error.NoSymbol;
    try testing.expectEqualStrings("short", a.name);
    try testing.expectEqual(@as(u32, 16), a.value);
    try testing.expect(a.isFunction());
    const b = it.next() orelse return error.NoSymbol;
    try testing.expectEqualStrings("a_long_name", b.name);
    try testing.expectEqual(@as(i16, -1), b.section);
    try testing.expect(!b.isFunction());
    try testing.expectEqual(null, it.next());
}
