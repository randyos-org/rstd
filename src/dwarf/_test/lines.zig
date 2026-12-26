//! Line programs, of the DWARF test programs and by hand.

const std = @import("std");
const dwarf = @import("../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const File = dwarf.File;
const line = dwarf.line;

test "dwarf: every marked line of a program has code" {
    for (common.programs) |prog| {
        var o: common.Opened = undefined;
        try o.init(prog.image);
        defer o.deinit();
        const f = &o.file;
        const add = common.entry(f, std.dwarf.TAG.subprogram, "dw_add") orelse return error.NoEntry;
        const table = (try line.ofUnit(o.arena(), f, add.unit)) orelse return error.NoLineTable;
        const marks = [_][]const u8{ "add_sum", "add_return", "sum_step", "main_add", "main_return" };
        for (marks) |m| {
            const want = common.markLine(m);
            var found = false;
            for (table.rows) |r| {
                if (r.end_sequence or r.line != want) continue;
                if (std.mem.endsWith(u8, table.files[r.file].name, "dwarf.c")) found = true;
            }
            // an optimizer may leave a line without code of its own
            try testing.expect(found or prog.optimized);
        }
        // the function's first row is at its first address, and rows of a
        // sequence go up
        const code = (try f.ranges(o.arena(), add))[0];
        var starts = false;
        for (table.rows, 0..) |r, i| {
            starts = starts or (r.address == code.min and !r.end_sequence);
            if (i != 0 and !table.rows[i - 1].end_sequence) try testing.expect(table.rows[i - 1].address <= r.address);
        }
        try testing.expect(starts);
        try testing.expect(table.rows[table.rows.len - 1].end_sequence);
        if (prog.version >= 5) try testing.expect(table.files[0].md5 != null);
    }
}

/// The line table of a made unit whose program is `body`, after a header
/// with a line base of -5, a range of 14 and an opcode base of 14, whose
/// opcode 13 takes two operands.
fn tableOf(arena: std.mem.Allocator, comptime version: u8, comptime names: []const u8, comptime body: []const u8) !line.Table {
    const machine = "\x01" ++ (if (version >= 4) "\x01" else "") ++ "\x01" ++ "\xfb" ++ "\x0e" ++ "\x0e" ++ "\x00\x01\x01\x01\x01\x00\x00\x00\x01\x00\x00\x01\x02";
    const after = machine ++ names;
    const start = "" ++ &[_]u8{ version, 0 } ++ (if (version >= 5) "\x08\x00" else "") ++ &[_]u8{ after.len, 0, 0, 0 };
    const whole = start ++ after ++ body;
    var s: dwarf.Sections = .{ .line = &[_]u8{ whole.len, 0, 0, 0 } ++ whole };
    s.abbrev = "\x01\x11\x00" ++ "\x03\x08" ++ "\x1b\x08" ++ "\x10\x17" ++ "\x00\x00" ++ "\x00";
    const unit = "\x04\x00\x00\x00\x00\x00\x08" ++ "\x01" ++ "unit.c\x00" ++ "/dir\x00" ++ "\x00\x00\x00\x00";
    s.info = &[_]u8{ unit.len, 0, 0, 0 } ++ unit;
    const f = try arena.create(File);
    f.* = try .open(arena, s);
    return (try line.ofUnit(arena, f, 0)) orelse error.NoLineTable;
}

test "dwarf: a line program's opcodes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const names = "inc\x00\x00" ++ "a.h\x00\x01\x02\x03" ++ "\x00";
    const program = "\x00\x09\x02\x00\x10\x00\x00\x00\x00\x00\x00" // set_address 0x1000
        ++ "\x03\x09" ++ "\x05\x07" ++ "\x01" // line 10, column 7, copy
        ++ "\x21" // special: 19 = 1 * 14 + 5, one byte on and the same line
        ++ "\x06" ++ "\x02\x03" ++ "\x13" // not a statement, 3 bytes on; special 5: the same place
        ++ "\x0d\x01\x02" // an opcode of the future
        ++ "\x08" ++ "\x09\x00\x01" ++ "\x01" // const_add_pc is 17 bytes, then 0x100 more
        ++ "\x00\x06\x03b.c\x00\x00" // define_file cut short
    ;
    try testing.expectError(error.Truncated, tableOf(arena_state.allocator(), 4, names, program));
    const good = program[0 .. program.len - 8] ++ "\x00\x08\x03b.c\x00\x00\x00\x00" ++ "\x04\x02\x0a\x0b\x07\x0c\x02" ++ "\x01" ++ "\x00\x01\x01";
    const t = try tableOf(arena_state.allocator(), 4, names, good);
    const rows = [_]line.Row{
        .{ .address = 0x1000, .file = 1, .line = 10, .column = 7, .is_stmt = true, .end_sequence = false },
        .{ .address = 0x1001, .file = 1, .line = 10, .column = 7, .is_stmt = true, .end_sequence = false },
        .{ .address = 0x1004, .file = 1, .line = 10, .column = 7, .is_stmt = false, .end_sequence = false },
        .{ .address = 0x1115, .file = 1, .line = 10, .column = 7, .is_stmt = false, .end_sequence = false },
        .{ .address = 0x1115, .file = 2, .line = 10, .column = 7, .is_stmt = false, .end_sequence = false },
        .{ .address = 0x1115, .file = 2, .line = 10, .column = 7, .is_stmt = false, .end_sequence = true },
    };
    try testing.expectEqualSlices(line.Row, &rows, t.rows);
    try testing.expectEqualStrings("/dir", t.dirs[0]);
    try testing.expectEqualStrings("inc", t.dirs[1]);
    try testing.expectEqual(@as(usize, 3), t.files.len);
    try testing.expectEqualStrings("unit.c", t.files[0].name);
    try testing.expectEqualDeep(line.SourceFile{ .name = "a.h", .dir = 1, .timestamp = 2 }, t.files[1]);
    try testing.expectEqualStrings("b.c", t.files[2].name);

    // version 2 has no operation count
    const old = try tableOf(arena_state.allocator(), 2, names, "\x01\x00\x01\x01");
    try testing.expectEqual(@as(usize, 2), old.rows.len);
}

test "dwarf: the files of a version 5 line program" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const names = "\x01\x01\x08" ++ "\x02" ++ "/dir\x00" ++ "inc\x00" ++ "\x03\x01\x08\x02\x0b\x05\x1e" ++ "\x01" ++ "a.h\x00" ++ "\x01" ++ "0123456789abcdef";
    const t = try tableOf(arena_state.allocator(), 5, names, "\x00\x01\x01");
    try testing.expectEqual(@as(usize, 2), t.dirs.len);
    try testing.expectEqualStrings("a.h", t.files[0].name);
    try testing.expectEqual(@as(u64, 1), t.files[0].dir);
    try testing.expectEqualStrings("0123456789abcdef", &(t.files[0].md5 orelse return error.NoChecksum));
}
