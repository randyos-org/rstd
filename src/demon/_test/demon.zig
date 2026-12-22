const std = @import("std");
const demon = @import("../__root__.zig");

const testing = std.testing;

test "demon: handles match by index and generation" {
    const a: demon.Handle = .{ .index = 3, .gen = 1 };
    try testing.expect(a.eql(.{ .index = 3, .gen = 1 }));
    try testing.expect(!a.eql(.{ .index = 3, .gen = 2 }));
    try testing.expect(!a.isZero());
    try testing.expect(demon.Handle.zero.isZero());
}

test "demon: an event's copy owns its strings and module info" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var path = "C:\\a\\b.exe".*;
    const info: demon.ModuleInfo = .{ .vsize = 0x2000, .module_path = &path, .debug_info_path = "b.pdb" };
    const e: demon.Event = .{ .kind = .load_module, .string = &path, .module_info = &info };
    const c = try e.clone(arena.allocator());
    path[0] = 'D';
    try testing.expectEqualStrings("C:\\a\\b.exe", c.string);
    // zwanzig-disable-next-line optional-unwrap -- cloned from an event with module info
    const ci = c.module_info.?;
    try testing.expect(ci != &info);
    try testing.expectEqualStrings("C:\\a\\b.exe", ci.module_path);
    try testing.expectEqualStrings("b.pdb", ci.debug_info_path);
    try testing.expectEqual(@as(u64, 0x2000), ci.vsize);
}
