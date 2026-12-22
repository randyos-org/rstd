//! CodeView's readers on bytes written by hand: numerics, records cut
//! short, field lists, line blocks, C13 sub-sections and the inline
//! annotations' integers. None may panic.

const std = @import("std");
const cv = @import("../__root__.zig");

const testing = std.testing;
const gpa = testing.allocator;

test "codeview: numerics" {
    const small = cv.parse.numericFromData(&.{ 0x34, 0x12 });
    try testing.expectEqual(cv.kinds.NumericKind.ushort, small.kind);
    try testing.expectEqual(@as(u64, 0x1234), small.toU64());
    try testing.expectEqual(@as(u64, 2), small.encoded_size);
    const short = cv.parse.numericFromData(&.{ 0x01, 0x80, 0xfb, 0xff });
    try testing.expectEqual(@as(i64, -5), short.toS64());
    try testing.expectEqual(@as(u64, @bitCast(@as(i64, -5))), short.toU64());
    try testing.expect(short.fitsInS64() and !short.fitsInU64());
    const ulong = cv.parse.numericFromData(&.{ 0x04, 0x80, 0x78, 0x56, 0x34, 0x12, 0xaa });
    try testing.expectEqual(@as(u64, 0x12345678), ulong.toU64());
    try testing.expectEqual(@as(u64, 6), ulong.encoded_size);
    const f = cv.parse.numericFromData(&.{ 0x05, 0x80, 0x00, 0x00, 0xc0, 0x3f });
    try testing.expectEqual(@as(f64, 1.5), f.toF64());
    // cut short, of an unsized kind, or out of bytes: nothing
    try testing.expectEqual(@as(u64, 0), cv.parse.numericFromData(&.{ 0x04, 0x80, 0x78 }).encoded_size);
    try testing.expectEqual(@as(u64, 0), cv.parse.numericFromData(&.{ 0x10, 0x80, 0x01, 0x02 }).encoded_size);
    try testing.expectEqual(@as(u64, 0), cv.parse.numericFromData(&.{0x01}).encoded_size);
    try testing.expectEqual(@as(u64, 0), cv.readNumeric(&.{ 1, 2 }, 5).encoded_size);
}

test "codeview: records cut short" {
    // a 2-byte LOCAL record is too short for its header: skipped, then the end
    const data = [_]u8{ 0x02, 0x00, 0x3e, 0x11, 0x08, 0x00, 0x3e, 0x11, 0x74, 0x00, 0x00, 0x00, 0x01, 0x00 };
    var it = cv.RecIter.init(&data, .symbol);
    const r = it.next() orelse return error.NoRecord;
    try testing.expectEqual(@as(usize, 6), r.data.len);
    try testing.expectEqual(@as(?cv.Record, null), it.next());
    // a size past the end, and a size below 2
    try testing.expectEqual(@as(?cv.Record, null), cv.readRecord(&.{ 0x10, 0x00, 0x3e, 0x11 }, 0, 1));
    try testing.expectEqual(@as(?cv.Record, null), cv.readRecord(&.{ 0x01, 0x00, 0x3e }, 0, 1));
    try testing.expectEqual(@as(?cv.Record, null), cv.readRecord(&.{ 0x02, 0x00 }, 0, 1));
    try testing.expectError(error.Malformed, cv.LeafStream.init(gpa, &.{ 0x08, 0x00, 0x01 }, 1));
    var s = try cv.LeafStream.init(gpa, &.{ 0x02, 0x00, 0x03, 0x12, 0x02, 0x00, 0x03, 0x12 }, 1);
    defer s.deinit(gpa);
    try testing.expectEqual(@as(u64, 2), s.count());
    try testing.expectEqual(cv.LeafKind.fieldlist, (s.getLeaf(1) orelse return error.NoLeaf).kind);
    try testing.expectEqual(@as(u32, 6), s.recRange(1).off);
    // a symbol's name stops at the end of its record without a zero
    try testing.expectEqualStrings("ab", cv.nameFromSymbol(.udt, &.{ 0x74, 0, 0, 0, 'a', 'b' }));
    try testing.expectEqualStrings("", cv.nameFromSymbol(.udt, &.{ 0x74, 0 }));
}

test "codeview: field lists" {
    // MEMBER (public, int, offset 4, "x"), padded, then ENUMERATE 9 "e"
    const list = [_]u8{
        0x0d, 0x15, 0x03, 0x00, 0x74, 0x00, 0x00, 0x00, 0x04, 0x00, 'x', 0x00,
        0x02, 0x15, 0x03, 0x00, 0x09, 0x00, 'e',  0x00,
    };
    var f: cv.FieldIter = .{};
    try testing.expect(f.nextField(&list));
    try testing.expectEqual(cv.LeafKind.member, f.kind);
    try testing.expectEqualStrings("x", f.name);
    try testing.expectEqual(@as(u64, 4), f.numeric[0].toU64());
    try testing.expectEqual(cv.leaf.MemberAccess.public, cv.leaf.FieldAttribs.access(3));
    try testing.expect(f.nextField(&list));
    try testing.expectEqualStrings("e", f.name);
    try testing.expectEqual(@as(u64, 9), f.numeric[0].toU64());
    try testing.expect(!f.nextField(&list));
    try testing.expect(!f.malformed);
    // an unknown member kind, and a name without its zero
    var bad: cv.FieldIter = .{};
    try testing.expect(!bad.nextField(&.{ 0x99, 0x99, 0, 0 }));
    try testing.expect(bad.malformed);
    var cut: cv.FieldIter = .{};
    try testing.expect(!cut.nextField(&.{ 0x02, 0x15, 0x03, 0x00, 0x09, 0x00, 'e' }));
    try testing.expect(cut.malformed);
    // a method list member with a virtual base offset (intro)
    var m: cv.FieldIter = .{};
    try testing.expect(m.nextMethod(&.{ 0x10, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00 }));
    try testing.expectEqual(@as(u32, 8), m.virtual_offset);
    try testing.expectEqual(@as(u64, 12), m.next_offset);
}

test "codeview: C13 sub-sections and line blocks cut short" {
    // one Lines sub-section, then a header that claims more than there is
    const good = [_]u8{ 0xf2, 0, 0, 0, 4, 0, 0, 0, 1, 2, 3, 4 };
    try testing.expect(cv.C13Stream.fromC13(&good) != null);
    try testing.expectEqual(@as(?cv.C13Stream, null), cv.C13Stream.fromC13(&(good ++ [_]u8{ 0xf4, 0, 0, 0, 9, 0, 0, 0, 1 })));
    try testing.expectEqual(@as(?cv.C13Stream, null), cv.C13Stream.fromData(&good));
    // a block whose line count does not fit its size
    var lines = cv.c13.LinesIter.init(&.{ 0, 0, 0, 0, 1, 0, 0, 0, 0x10, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0x14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
    try testing.expect(!lines.next());
    try testing.expect(lines.malformed);
    var short = cv.c13.LinesIter.init(&.{ 0, 0 });
    try testing.expect(!short.next());
    const inl = cv.c13.InlineeIter.init(&.{ 7, 0, 0, 0 });
    try testing.expect(inl.malformed);
    try testing.expectEqual(@as(?cv.c13.ChecksumRead, null), cv.c13.checksumFromData(&.{ 1, 0, 0, 0, 16, 1, 0xaa }, 0));
    try testing.expectEqual(@as(?[]const u8, null), cv.c13.nameFromStringTable("abc", 1));
}

test "codeview: inline annotations' integers" {
    var v: u32 = 0;
    try testing.expectEqual(@as(u64, 1), cv.info.decodeInlineAnnotU32(&.{0x7f}, 0, &v));
    try testing.expectEqual(@as(u32, 0x7f), v);
    try testing.expectEqual(@as(u64, 2), cv.info.decodeInlineAnnotU32(&.{ 0x81, 0x02 }, 0, &v));
    try testing.expectEqual(@as(u32, 0x102), v);
    try testing.expectEqual(@as(u64, 4), cv.info.decodeInlineAnnotU32(&.{ 0xc1, 0x02, 0x03, 0x04 }, 0, &v));
    try testing.expectEqual(@as(u32, 0x01020304), v);
    try testing.expectEqual(@as(u64, 0), cv.info.decodeInlineAnnotU32(&.{ 0xc1, 0x02 }, 0, &v));
    try testing.expectEqual(@as(u64, 0), cv.info.decodeInlineAnnotU32(&.{0xe0}, 0, &v));
    try testing.expectEqual(@as(i32, -1), cv.info.inlineAnnotSignedFromUnsignedOperand(3));
    try testing.expectEqual(@as(i32, 2), cv.info.inlineAnnotSignedFromUnsignedOperand(4));
    // an unknown annotation ends the decoding with an error
    var d = cv.InlineSiteDecoder.init(0, 10, 0x1000);
    try testing.expectEqual(cv.inline_site.StepFlags.@"error", d.step(&.{0x0d}).flags);
    // code offset 4: the file and the first line; length 8: the range
    const annots = [_]u8{ 0x01, 0x04, 0x04, 0x08, 0x00 };
    var e = cv.InlineSiteDecoder.init(0, 10, 0x1000);
    const first = e.step(&annots);
    try testing.expectEqual(cv.inline_site.StepFlags.emit_file | cv.inline_site.StepFlags.emit_line, first.flags);
    try testing.expectEqual(@as(u64, 10), first.ln);
    try testing.expectEqual(@as(u64, 0x1004), first.line_voff);
    const second = e.step(&annots);
    try testing.expectEqual(cv.inline_site.StepFlags.emit_range, second.flags);
    try testing.expectEqual(@as(u64, 0x1004), second.range.min);
    try testing.expectEqual(@as(u64, 0x100c), second.range.max);
    // gaps cut a defined range
    const parts = try cv.info.definedRangesFromGaps(gpa, .{ .min = 100, .max = 200 }, &.{ 10, 0, 5, 0 });
    defer gpa.free(parts);
    try testing.expectEqual(@as(usize, 2), parts.len);
    try testing.expectEqual(@as(u64, 110), parts[0].max);
    try testing.expectEqual(@as(u64, 115), parts[1].min);
}
