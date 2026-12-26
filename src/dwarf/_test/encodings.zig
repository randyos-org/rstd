//! DWARF's encodings on hand-made bytes.

const std = @import("std");
const cursor = @import("../cursor.zig");
const form = @import("../form.zig");
const abbrev = @import("../abbrev.zig");
const header = @import("../header.zig");

const testing = std.testing;
const FORM = std.dwarf.FORM;
const Cursor = cursor.Cursor;

const v5: form.Encoding = .{ .version = 5, .format = .@"32", .addr_size = 8 };
const v2: form.Encoding = .{ .version = 2, .format = .@"32", .addr_size = 8 };
const v5_64: form.Encoding = .{ .version = 5, .format = .@"64", .addr_size = 4 };

fn one(f: u64, data: []const u8, enc: form.Encoding) !form.Value {
    var c: Cursor = .at(data, 0);
    const v = try form.read(&c, f, -7, enc);
    try testing.expect(c.atEnd());
    return v;
}

test "dwarf: the values of forms" {
    try testing.expectEqual(form.Value{ .address = 0x0807060504030201 }, try one(FORM.addr, "\x01\x02\x03\x04\x05\x06\x07\x08", v5));
    try testing.expectEqual(form.Value{ .address = 0x04030201 }, try one(FORM.addr, "\x01\x02\x03\x04", v5_64));
    try testing.expectEqual(form.Value{ .address_index = 0x030201 }, try one(FORM.addrx3, "\x01\x02\x03", v5));
    try testing.expectEqual(form.Value{ .string_index = 300 }, try one(FORM.strx, "\xac\x02", v5));
    try testing.expectEqual(form.Value{ .string_offset = 1 }, try one(FORM.strp, "\x01\x00\x00\x00\x00\x00\x00\x00", v5_64));
    try testing.expectEqual(form.Value{ .unit_ref = 0x1234 }, try one(FORM.ref2, "\x34\x12", v5));
    try testing.expectEqual(form.Value{ .info_ref = 5 }, try one(FORM.ref_addr, "\x05\x00\x00\x00", v5));
    try testing.expectEqual(form.Value{ .info_ref = 5 }, try one(FORM.ref_addr, "\x05\x00\x00\x00\x00\x00\x00\x00", v2));
    try testing.expectEqual(form.Value{ .signed = -7 }, try one(FORM.implicit_const, "", v5));
    try testing.expectEqual(form.Value{ .flag = true }, try one(FORM.flag_present, "", v5));
    try testing.expectEqual(form.Value{ .signed = -2 }, try one(FORM.indirect, "\x0d\x7e", v5));
    try testing.expectEqualStrings("abc", (try one(FORM.string, "abc\x00", v5)).string);
    try testing.expectEqualStrings("xy", (try one(FORM.exprloc, "\x02xy", v5)).expression);
    try testing.expectEqualStrings("xy", (try one(FORM.block2, "\x02\x00xy", v5)).block);

    var c: Cursor = .at("\x02x", 0);
    try testing.expectError(error.Truncated, form.read(&c, FORM.exprloc, 0, v5));
    c = .at("\x00", 0);
    try testing.expectError(error.UnknownForm, form.read(&c, 0x7777, 0, v5));
    c = .at("\x16", 0);
    try testing.expectError(error.UnknownForm, form.read(&c, FORM.indirect, 0, v5));
}

test "dwarf: numbers with their signs" {
    const byte = try one(FORM.data1, "\xfe", v5);
    try testing.expectEqual(@as(?u64, 0xfe), byte.toUnsigned());
    try testing.expectEqual(@as(?i64, -2), byte.toSigned());
    try testing.expectEqual(@as(?i64, 0xfe), (try one(FORM.udata, "\xfe\x01", v5)).toSigned());
    // a section offset before `sec_offset` was a form
    try testing.expectEqual(@as(?u64, 9), (try one(FORM.data4, "\x09\x00\x00\x00", v2)).toOffset());
    try testing.expectEqual(@as(?u64, null), byte.toOffset());
}

test "dwarf: an abbreviation table, its codes in order and not" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // code, tag, children, then name and form pairs up to a pair of zeros
    const first = "\x01\x11\x01" ++ "\x03\x08" ++ "\x0b\x21\x7f" ++ "\x00\x00";
    const second = "\x02\x24\x00" ++ "\x00\x00";
    const t: abbrev.Table = try .parse(arena, "pad" ++ first ++ second ++ "\x00", 3);
    const cu = t.find(1) orelse return error.NoAbbrev;
    try testing.expectEqual(std.dwarf.TAG.compile_unit, cu.tag);
    try testing.expect(cu.has_children);
    try testing.expectEqual(@as(usize, 2), cu.attrs.len);
    try testing.expectEqual(@as(i64, -1), cu.attrs[1].implicit);
    try testing.expectEqual(std.dwarf.TAG.base_type, (t.find(2) orelse return error.NoAbbrev).tag);
    try testing.expect(t.find(0) == null and t.find(3) == null);

    const swapped: abbrev.Table = try .parse(arena, second ++ first ++ "\x00", 0);
    try testing.expectEqual(std.dwarf.TAG.compile_unit, (swapped.find(1) orelse return error.NoAbbrev).tag);
    try testing.expect(swapped.find(3) == null);
    try testing.expectError(error.Truncated, abbrev.Table.parse(arena, first, 0));
}

test "dwarf: unit headers of each version" {
    const units = "\x08\x00\x00\x00" ++ "\x04\x00" ++ "\x10\x00\x00\x00" ++ "\x08" ++ "\x00" // version 4
    ++ "\x00\x00\x00\x00" // padding
    ++ "\x02\x00\x00\x00" ++ "\x09\x00" // a version of the future
    ++ "\xff\xff\xff\xff" ++ "\x1c\x00\x00\x00\x00\x00\x00\x00" ++ "\x05\x00" ++ "\x02\x08" ++ "\x20\x00\x00\x00\x00\x00\x00\x00" ++ "SIGNATUR" ++ "\x18\x00\x00\x00\x00\x00\x00\x00";
    var it: header.Iterator = .{ .info = units };
    const a = (try it.next()) orelse return error.NoUnit;
    try testing.expectEqual(@as(u16, 4), a.encoding.version);
    try testing.expectEqual(@as(u64, 0x10), a.abbrev_off);
    try testing.expectEqual(@as(u8, 8), a.encoding.addr_size);
    try testing.expectEqual(@as(u64, 11), a.entries_off);
    try testing.expectEqual(@as(u64, 12), a.end);
    const b = (try it.next()) orelse return error.NoUnit;
    try testing.expectEqual(std.dwarf.Format.@"64", b.encoding.format);
    try testing.expectEqual(std.dwarf.UT.type, b.unit_type);
    try testing.expectEqual(@as(u64, 0x18), b.type_off);
    try testing.expectEqual(std.mem.readInt(u64, "SIGNATUR", .little), b.type_signature);
    try testing.expectEqual(@as(?header.UnitHeader, null), try it.next());

    it = .{ .info = "\x08\x00\x00\x00\x04\x00" };
    try testing.expectError(error.BadUnitLength, it.next());
}
