//! Location lists and expressions, by hand and in the optimized program.

const std = @import("std");
const dwarf = @import("../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const AT = std.dwarf.AT;
const OP = std.dwarf.OP;
const TAG = std.dwarf.TAG;
const File = dwarf.File;
const Op = dwarf.expr.Op;

const v5: dwarf.Encoding = .{ .version = 5, .format = .@"32", .addr_size = 8 };

test "dwarf: the operands of operations" {
    const cases = [_]struct { []const u8, Op }{
        .{ "\x03\x01\x00\x00\x00\x00\x00\x00\x80", .{ .code = OP.addr, .off = 0, .a = 0x8000000000000001 } },
        .{ "\x09\xff", .{ .code = OP.const1s, .off = 0, .a = std.math.maxInt(u64) } },
        .{ "\x0a\xff\xff", .{ .code = OP.const2u, .off = 0, .a = 0xffff } },
        .{ "\x10\x80\x01", .{ .code = OP.constu, .off = 0, .a = 128 } },
        .{ "\x3f", .{ .code = OP.lit15, .off = 0 } },
        .{ "\x76\x7c", .{ .code = OP.breg6, .off = 0, .a = @bitCast(@as(i64, -4)) } },
        .{ "\x92\x11\x7c", .{ .code = OP.bregx, .off = 0, .a = 17, .b = @bitCast(@as(i64, -4)) } },
        .{ "\x28\xfd\xff", .{ .code = OP.bra, .off = 0, .a = @bitCast(@as(i64, -3)) } },
        .{ "\x9e\x02hi", .{ .code = OP.implicit_value, .off = 0, .block = "hi" } },
        .{ "\xa4\x20\x02hi", .{ .code = OP.const_type, .off = 0, .a = 32, .block = "hi" } },
        .{ "\xa6\x04\x20", .{ .code = OP.deref_type, .off = 0, .a = 4, .b = 32 } },
        .{ "\xa0\x07\x00\x00\x00\x08", .{ .code = OP.implicit_pointer, .off = 0, .a = 7, .b = 8 } },
        .{ "\x9d\x03\x04", .{ .code = OP.bit_piece, .off = 0, .a = 3, .b = 4 } },
    };
    for (cases) |c| {
        var it: dwarf.expr.Iterator = .init(c[0], v5);
        try testing.expectEqualDeep(@as(?Op, c[1]), try it.next());
        try testing.expectEqual(@as(?Op, null), try it.next());
    }
    var it: dwarf.expr.Iterator = .init("\xef", v5);
    try testing.expectError(error.UnknownOperation, it.next());
    it = .init("\x0a\x01", v5);
    try testing.expectError(error.Truncated, it.next());
}

test "dwarf: an optimized program's locations read" {
    var o: common.Opened = undefined;
    try o.init(common.programs[2].image);
    defer o.deinit();
    const f = &o.file;
    var lists: usize = 0;
    for (f.units, 0..) |*u, ui| {
        for (u.dies, 0..) |*d, di| {
            if (d.tag() != TAG.formal_parameter and d.tag() != TAG.variable) continue;
            const v = u.attr(@intCast(di), AT.location) orelse continue;
            if (v == .expression) continue;
            lists += 1;
            const list = try dwarf.loclist.read(o.arena(), f, @intCast(ui), v);
            try testing.expect(list.len > 0);
            for (list) |e| {
                const r = e.range orelse continue;
                try testing.expect(r.min < r.max);
                var it: dwarf.expr.Iterator = .init(e.expression, u.header.encoding);
                while (try it.next()) |_| {}
            }
        }
    }
    try testing.expect(lists > 0);
}

test "dwarf: a location list of version 4" {
    const list = common.word(0x10) ++ common.word(0x20) ++ "\x01\x00\x50" ++ common.word(5) ++ common.word(5) ++ "\x01\x00\x51" ++
        common.word(std.math.maxInt(u64)) ++ common.word(0x9000) ++ common.word(1) ++ common.word(2) ++ "\x02\x00\x91\x08" ++ common.word(0) ++ common.word(0);
    var l: common.Lists = undefined;
    try l.init(4, .{ .loc = list });
    defer l.deinit();
    const got = try dwarf.loclist.read(l.arena(), &l.file, 0, .{ .section_offset = 0 });
    try testing.expectEqualDeep(@as([]const dwarf.loclist.Entry, &.{
        .{ .range = .{ .min = 0x1010, .max = 0x1020 }, .expression = "\x50" },
        .{ .range = .{ .min = 0x9001, .max = 0x9002 }, .expression = "\x91\x08" },
    }), got);
}

test "dwarf: a location list of version 5, every kind of entry" {
    const list = "\x09\x00\x01" ++ "\x04\x10\x20\x01\x50" ++ "\x01\x01" ++ "\x04\x01\x02\x01\x51" ++ "\x02\x00\x01\x01\x52" ++ "\x03\x00\x08\x01\x53" ++
        "\x06" ++ common.word(0x7000) ++ "\x04\x00\x03\x01\x54" ++ "\x07" ++ common.word(0x10) ++ common.word(0x18) ++ "\x01\x55" ++
        "\x08" ++ common.word(0x30) ++ "\x04\x01\x56" ++ "\x05\x01\x57" ++ "\x00";
    const lists = "\x00\x00\x00\x00\x05\x00\x08\x00\x01\x00\x00\x00" ++ "\x04\x00\x00\x00" ++ list;
    const addrs = "\x00\x00\x00\x00\x05\x00\x08\x00" ++ common.word(0x2000) ++ common.word(0x3000);
    var l: common.Lists = undefined;
    try l.init(5, .{ .loclists = lists, .addr = addrs });
    defer l.deinit();
    const got = try dwarf.loclist.read(l.arena(), &l.file, 0, .{ .location_list_index = 0 });
    const want = [_]?File.Range{
        .{ .min = 0x1010, .max = 0x1020 }, .{ .min = 0x3001, .max = 0x3002 }, .{ .min = 0x2000, .max = 0x3000 },
        .{ .min = 0x2000, .max = 0x2008 }, .{ .min = 0x7000, .max = 0x7003 }, .{ .min = 0x10, .max = 0x18 },
        .{ .min = 0x30, .max = 0x34 },     null,
    };
    try testing.expectEqual(want.len, got.len);
    for (want, got, 0..) |w, g, i| {
        try testing.expectEqualDeep(w, g.range);
        try testing.expectEqual(@as(u8, OP.reg0) + @as(u8, @intCast(i)), g.expression[0]);
    }
}
