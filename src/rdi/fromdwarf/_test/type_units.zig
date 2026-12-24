//! A type in a unit of its own, as GCC's `-fdebug-types-section` puts it;
//! Clang does not for Windows, so the units are made by hand.

const std = @import("std");
const dwarf = @import("../../../dwarf/__root__.zig");
const pe = @import("../../../pe/__root__.zig");
const context = @import("../context.zig");
const type_table = @import("../types/table.zig");
const udts = @import("../types/udts.zig");
const units = @import("../units.zig");
const common = @import("common.zig");

const testing = std.testing;

const abbrevs = "\x01\x41\x01\x10\x17\x00\x00" ++ // type unit: statement list
    "\x02\x13\x00\x03\x08\x0b\x0b\x3a\x0b\x3b\x0b\x00\x00" ++ // structure: name, size, file, line
    "\x03\x11\x01\x03\x08\x00\x00" ++ // compile unit: name
    "\x04\x13\x00\x3c\x19\x69\x20\x00\x00" ++ // structure: a declaration, by signature
    "\x00";
const type_unit = "\x27\x00\x00\x00" ++ "\x05\x00\x02\x08\x00\x00\x00\x00" ++ "SIGNATUR" ++ "\x1d\x00\x00\x00" ++
    "\x01\x00\x00\x00\x00" ++ "\x02made\x00\x0c\x01\x07" ++ "\x00" ++ "\x00\x00\x00\x00";
/// The same unit as DWARF 4 has it, in a section of its own.
const type_unit_4 = "\x26\x00\x00\x00" ++ "\x04\x00\x00\x00\x00\x00\x08" ++ "SIGNATUR" ++ "\x1c\x00\x00\x00" ++
    "\x01\x00\x00\x00\x00" ++ "\x02made\x00\x0c\x01\x07" ++ "\x00" ++ "\x00\x00\x00\x00";
const compile_unit = "\x17\x00\x00\x00" ++ "\x05\x00\x01\x08\x00\x00\x00\x00" ++
    "\x03a.c\x00" ++ "\x04SIGNATUR" ++ "\x00";

test "rdi fromdwarf: a type in a unit of its own" {
    // two of them share the line table of the program
    try expectMade(type_unit ++ type_unit ++ compile_unit, "", .{ 0, 1 }, 2);
    try expectMade(compile_unit, type_unit_4 ++ type_unit_4, .{ 1, 2 }, 0);
}

fn expectMade(info_section: []const u8, types_section: []const u8, made: [2]u32, by: u32) !void {
    var o: common.dwarf_common.Opened = undefined;
    const image = common.programs[1].image;
    try o.init(image);
    defer o.deinit();
    const arena = o.arena();
    var sections = o.file.sections.*;
    sections.abbrev = abbrevs;
    sections.info = info_section;
    sections.types = types_section;
    const file: dwarf.File = try .open(arena, sections);
    try testing.expectEqual(@as(usize, 3), file.units.len);

    const info: pe.BinInfo = try .init(arena, image);
    var c: context.Context = .{ .arena = arena, .p = &.{ .exe_data = image }, .info = &info, .f = &file };
    try units.build(&c);
    try type_table.build(&c);
    try udts.build(&c);
    // the compile unit alone is a unit
    try testing.expectEqual(@as(u64, 1), c.units.total_count);
    try testing.expectEqualStrings("a.c", c.unit_states[by].dst.unit_name);
    try testing.expectEqual(c.unit_states[made[0]].files.made.ptr, c.unit_states[made[1]].files.made.ptr);

    const declared = try type_table.fromRef(&c, .{ .unit = by, .die = 1 }) orelse return error.NoType;
    try testing.expectEqual(.@"struct", declared.kind);
    try testing.expectEqualStrings("made", declared.name);
    try testing.expectEqual(@as(u32, 12), declared.byte_size);
    const udt = declared.udt orelse return error.NoUdt;
    try testing.expectEqual(@as(u32, 7), udt.line);
    const src_file = udt.src_file orelse return error.NoSourceFile;
    try testing.expect(std.mem.endsWith(u8, src_file.path, "dwarf.c"));
}
