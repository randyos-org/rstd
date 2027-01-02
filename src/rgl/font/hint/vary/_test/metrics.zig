//! Tests: `MVAR` values and `vmtx` vertical metrics on hand-built tables.

const std = @import("std");
const rstd = @import("rstd");
const Mvar = rstd.rgl.font.hint.vary.Mvar;
const vmtx = @import("../../truetype/load/vmtx.zig");

const testing = std.testing;

/// An `MVAR` with records `hasc` and `hdsc` on items 0 and 1 of a store
/// whose one region peaks at the end of its one axis; item 0's delta is
/// 50 there, item 1's -20. The second record's item is `outer`, `inner`.
fn mvarTable(comptime outer: u16, comptime inner: u16) [60]u8 {
    // version 1.0, reserved, record size 8, 2 records, store at 28
    const header = [_]u8{ 0, 1, 0, 0, 0, 0, 0, 8, 0, 2, 0, 28 };
    const records = "hasc".* ++ be(0) ++ be(0) ++ "hdsc".* ++ be(outer) ++ be(inner);
    // store: format 1, regions at 12, one data at 22
    const store = [_]u8{ 0, 1, 0, 0, 0, 12, 0, 1, 0, 0, 0, 22 };
    // one axis, one region: 0 to 1 peaking at 1
    const regions = [_]u8{ 0, 1, 0, 1, 0, 0, 0x40, 0, 0x40, 0 };
    // two items, byte deltas on region 0: 50 and -20
    const data = [_]u8{ 0, 2, 0, 0, 0, 1, 0, 0, 50, @bitCast(@as(i8, -20)) };
    return header ++ records ++ store ++ regions ++ data;
}

fn be(v: u16) [2]u8 {
    return .{ @intCast(v >> 8), @truncate(v) };
}

test "vary MVAR: the typo ascender and descender at an instance, and a bad record drops the table" {
    const al = testing.allocator;
    const table = mvarTable(0, 1);
    var m = (try Mvar.init(al, &table, 1)).?;
    defer m.deinit(al);
    try testing.expectEqual(@as(i16, 850), m.value(.hasc, 800, &.{0x10000}));
    try testing.expectEqual(@as(i16, -220), m.value(.hdsc, -200, &.{0x10000}));
    // half way: 25 and -10, rounded as FreeType rounds
    try testing.expectEqual(@as(i16, 825), m.value(.hasc, 800, &.{0x8000}));
    try testing.expectEqual(@as(i16, -210), m.value(.hdsc, -200, &.{0x8000}));
    try testing.expectEqual(@as(i16, 800), m.value(.hasc, 800, &.{0}));
    // a record past its data's items
    const bad = mvarTable(0, 2);
    try testing.expect(try Mvar.init(al, &bad, 1) == null);
    // a record with no variation data keeps its value
    const none = mvarTable(0xFFFF, 0xFFFF);
    var n = (try Mvar.init(al, &none, 1)).?;
    defer n.deinit(al);
    try testing.expectEqual(@as(i16, -200), n.value(.hdsc, -200, &.{0x10000}));
    try testing.expectEqual(@as(i16, 850), n.value(.hasc, 800, &.{0x10000}));
}

test "vary vmtx: long metrics, a bearing past them, and a glyph past the bearings" {
    var vhea: [36]u8 = @splat(0);
    vhea[35] = 2;
    const table = [_]u8{ 0x03, 0xE8, 0, 100, 0x03, 0x84, 0, 80, 0, 70 };
    const t = vmtx.tables(&vhea, &table).?;
    try testing.expectEqual(vmtx.Metrics{ .bearing = 100, .advance = 1000 }, vmtx.get(t[0], t[1], 0));
    try testing.expectEqual(vmtx.Metrics{ .bearing = 80, .advance = 900 }, vmtx.get(t[0], t[1], 1));
    try testing.expectEqual(vmtx.Metrics{ .bearing = 70, .advance = 900 }, vmtx.get(t[0], t[1], 2));
    try testing.expectEqual(vmtx.Metrics{ .bearing = 0, .advance = 900 }, vmtx.get(t[0], t[1], 3));
    // a short `vhea` is not read
    try testing.expect(vmtx.tables(vhea[0..30], &table) == null);
}
