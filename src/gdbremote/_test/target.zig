const std = @import("std");
const target = @import("../target.zig");

const testing = std.testing;

const Files = struct {
    files: []const [2][]const u8,

    pub fn document(f: Files, _: std.mem.Allocator, name: []const u8) ![]const u8 {
        for (f.files) |x| if (std.mem.eql(u8, x[0], name)) return x[1];
        return error.NoSuchDocument;
    }
};

test "gdbremote target: a description in two documents" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const d = try target.read(arena.allocator(), Files{ .files = &.{
        .{
            "target.xml",
            \\<?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd">
            \\<target><architecture> i386:x86-64 </architecture><xi:include href="core.xml"/>
            \\<feature name="more"><reg name="last" bitsize="8" regnum="9"/><reg name="after" bitsize="80" group="float"/></feature></target>
        },
        .{
            "core.xml",
            \\<feature name="org.gnu.gdb.i386.core"><flags id="f" size="4"><field name="CF" start="0" end="0"/></flags>
            \\<reg name="rax" bitsize="64" type="int64" regnum="0"/><reg name="eflags" bitsize="32" type="f"/></feature>
        },
    } });
    try testing.expectEqualStrings("i386:x86-64", d.architecture);
    try testing.expectEqual(4, d.registers.len);
    try testing.expectEqual(1, d.byName("eflags").?.number);
    try testing.expectEqual(8, d.byName("eflags").?.offset);
    try testing.expectEqualStrings("after", d.byNumber(10).?.name);
    try testing.expectEqual(13, d.byNumber(10).?.offset);
    try testing.expectEqual(23, d.size);
    try testing.expectEqual(null, d.byNumber(5));
}

test "gdbremote target: descriptions that are wrong" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { []const u8, anyerror }{
        .{ "<target><xi:include href=\"target.xml\"/></target>", error.IncludesTooDeep },
        .{ "<target><reg name=\"a\"/></target>", error.RegisterInvalid },
        .{ "<target><reg name=\"a\" bitsize=\"99999999\"/></target>", error.RegisterInvalid },
        .{ "<target><reg name=\"a\" bitsize=\"8\" regnum=\"1\"/><reg name=\"b\" bitsize=\"8\" regnum=\"1\"/></target>", error.RegisterInvalid },
        .{ "<target><reg name=\"a\"", error.XmlInvalid },
        .{ "<target><xi:include href=\"none\"/></target>", error.NoSuchDocument },
    }) |c| try testing.expectError(c[1], target.read(a, Files{ .files = &.{.{ "target.xml", c[0] }} }));
}
