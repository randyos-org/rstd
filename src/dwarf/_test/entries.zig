//! Units' entries, their references and ranges, on the DWARF test
//! programs and on hand-made lists.

const std = @import("std");
const dwarf = @import("../__root__.zig");
const common = @import("common.zig");

const testing = std.testing;
const AT = std.dwarf.AT;
const TAG = std.dwarf.TAG;
const File = dwarf.File;
const Range = File.Range;

test "dwarf: a program's functions with their scopes, types and code" {
    for (common.programs) |prog| {
        var o: common.Opened = undefined;
        try o.init(prog.image);
        defer o.deinit();
        const f = &o.file;
        try testing.expectEqual(@as(usize, 0), f.bad_unit_count);

        const add = common.entry(f, TAG.subprogram, "dw_add") orelse return error.NoEntry;
        const up = f.parent(add) orelse return error.NoParent;
        try testing.expectEqual(TAG.compile_unit, f.tag(up));
        try testing.expectEqualStrings("int", f.name(f.attrTarget(add, AT.type) orelse return error.NoType));
        const code = try f.ranges(o.arena(), add);
        try testing.expectEqual(@as(usize, 1), code.len);
        // the parameters come first, in order
        const u = &f.units[add.unit];
        var it = u.children(add.die);
        for ([_][]const u8{ "a", "b" }) |want| {
            const p: File.Ref = .{ .unit = add.unit, .die = it.next() orelse return error.NoChild };
            try testing.expectEqual(TAG.formal_parameter, f.tag(p));
            try testing.expectEqualStrings(want, f.name(p));
        }
        // the unit covers its functions
        var covered = false;
        for (try f.ranges(o.arena(), up)) |r| covered = covered or (r.min <= code[0].min and code[0].max <= r.max);
        try testing.expect(covered);
    }
}

test "dwarf: an inlined subroutine leads to its function" {
    for (common.programs) |prog| {
        var o: common.Opened = undefined;
        try o.init(prog.image);
        defer o.deinit();
        const f = &o.file;
        var found: usize = 0;
        for (f.units, 0..) |*u, ui| {
            for (u.dies, 0..) |*d, di| {
                if (d.tag() != TAG.inlined_subroutine) continue;
                const r: File.Ref = .{ .unit = @intCast(ui), .die = @intCast(di) };
                const name = f.name(r);
                if (!std.mem.eql(u8, name, "dw_twice")) continue;
                found += 1;
                const origin = f.origin(r) orelse return error.NoOrigin;
                try testing.expectEqual(TAG.subprogram, f.tag(origin));
                // `dw_twice` is inlined through `dw_nested`
                var up = f.parent(r);
                while (up) |p| : (up = f.parent(p)) if (std.mem.eql(u8, f.name(p), "dw_nested")) break;
                try testing.expect(up != null);
            }
        }
        // the optimizer folds the two away
        try testing.expect(found > 0 or prog.optimized);
    }
}

test "dwarf: every parent holds its children" {
    var o: common.Opened = undefined;
    try o.init(common.programs[1].image);
    defer o.deinit();
    for (o.file.units) |*u| {
        for (u.dies, 0..) |*d, i| {
            try testing.expectEqual(@as(?u32, @intCast(i)), u.dieAt(d.off));
            var it = u.children(@intCast(i));
            var last: u32 = @as(u32, @intCast(i)) + 1;
            while (it.next()) |c| {
                try testing.expectEqual(@as(u32, @intCast(i)), u.dies[c].parent);
                last = u.dies[c].next;
            }
            try testing.expectEqual(d.next, last);
        }
        try testing.expectEqual(u.dies.len, u.dies[0].next);
    }
}

test "dwarf: a range list of version 4, with a new base" {
    var l: common.Lists = undefined;
    try l.init(4, .{ .ranges = common.word(0x10) ++ common.word(0x20) ++ common.word(5) ++ common.word(5) ++ common.word(std.math.maxInt(u64)) ++ common.word(0x9000) ++ common.word(1) ++ common.word(2) ++ common.word(0) ++ common.word(0) });
    defer l.deinit();
    const got = try l.file.ranges(l.arena(), .{ .unit = 0, .die = 0 });
    try testing.expectEqualSlices(Range, &.{ .{ .min = 0x1010, .max = 0x1020 }, .{ .min = 0x9001, .max = 0x9002 } }, got);
}

test "dwarf: a range list of version 5, every kind of entry" {
    // a header, a table of one offset, and at 12 + 4 the list
    const list = "\x04\x10\x20" ++ "\x01\x01" ++ "\x04\x01\x02" ++ "\x02\x00\x01" ++ "\x03\x00\x08" ++
        "\x05" ++ common.word(0x7000) ++ "\x04\x00\x03" ++ "\x06" ++ common.word(0x10) ++ common.word(0x18) ++ "\x07" ++ common.word(0x30) ++ "\x04" ++ "\x00";
    const lists = "\x00\x00\x00\x00\x05\x00\x08\x00\x01\x00\x00\x00" ++ "\x04\x00\x00\x00" ++ list;
    const addrs = "\x00\x00\x00\x00\x05\x00\x08\x00" ++ common.word(0x2000) ++ common.word(0x3000);
    var l: common.Lists = undefined;
    try l.init(5, .{ .rnglists = lists, .addr = addrs });
    defer l.deinit();
    const got = try l.file.ranges(l.arena(), .{ .unit = 0, .die = 1 });
    try testing.expectEqualSlices(Range, &.{
        .{ .min = 0x1010, .max = 0x1020 },
        .{ .min = 0x3001, .max = 0x3002 },
        .{ .min = 0x2000, .max = 0x3000 },
        .{ .min = 0x2000, .max = 0x2008 },
        .{ .min = 0x7000, .max = 0x7003 },
        .{ .min = 0x10, .max = 0x18 },
        .{ .min = 0x30, .max = 0x34 },
    }, got);
}
