//! The reader on the DWARF test programs (`build/testbins.zig`).

const std = @import("std");
const dwarf = @import("../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const gpa = testing.allocator;

test "dwarf: the sections and units of a PE image" {
    for (common.programs) |prog| {
        const s = try common.sectionsOf(prog.image);
        try testing.expect(s.hasInfo() and s.line.len != 0 and s.str.len != 0);
        try testing.expectEqual(prog.version >= 5, s.addr.len != 0 and s.str_offsets.len != 0 and s.line_str.len != 0);
        var it: dwarf.header.Iterator = .{ .info = s.info };
        var count: usize = 0;
        while (try it.next()) |h| : (count += 1) {
            try testing.expectEqual(prog.version, h.encoding.version);
            try testing.expectEqual(@as(u8, 8), h.encoding.addr_size);
            var arena_state: std.heap.ArenaAllocator = .init(gpa);
            defer arena_state.deinit();
            const table: dwarf.abbrev.Table = try .parse(arena_state.allocator(), s.abbrev, h.abbrev_off);
            var c: dwarf.cursor.Cursor = .at(s.info, h.entries_off);
            const root = table.find(try c.uleb()) orelse return error.NoAbbrev;
            try testing.expectEqual(std.dwarf.TAG.compile_unit, root.tag);
        }
        try testing.expect(count >= 1);
    }
}
