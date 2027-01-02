const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;
const Selection = text.Selection;

fn expectText(b: *const Buffer, want: []const u8) !void {
    const got = try b.slice(testing.allocator, .{ .min = 0, .max = b.len() });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "text: lines, points and their endings" {
    var b = try Buffer.initText(testing.allocator, "ab\ncd\r\n\nef");
    defer b.deinit();
    try testing.expectEqual(@as(u64, 4), b.lineCount());
    try testing.expectEqual(text.Range{ .min = 0, .max = 2 }, b.lineRange(0));
    try testing.expectEqual(text.Range{ .min = 3, .max = 5 }, b.lineRange(1));
    try testing.expectEqual(text.Range{ .min = 7, .max = 7 }, b.lineRange(2));
    try testing.expectEqual(text.Range{ .min = 8, .max = 10 }, b.lineRange(3));
    try testing.expectEqual(text.Point{ .row = 1, .column = 1 }, b.pointOf(4));
    try testing.expectEqual(@as(u64, 9), b.offsetOf(.{ .row = 3, .column = 1 }));
    // a column past the line's text stays on the line
    try testing.expectEqual(@as(u64, 5), b.offsetOf(.{ .row = 1, .column = 40 }));
    try testing.expectEqual(@as(u64, 3), b.lineOf(9));
}

test "text: an empty buffer" {
    var b = try Buffer.init(testing.allocator);
    defer b.deinit();
    try testing.expectEqual(@as(u64, 1), b.lineCount());
    try testing.expectEqual(text.Range{}, b.lineRange(0));
    try testing.expectEqualStrings("", b.chunkAt(0));
    try b.replace(.{}, "x\ny");
    try expectText(&b, "x\ny");
    try testing.expectEqual(@as(u64, 2), b.lineCount());
}

test "text: replacing moves the selections and is undone" {
    var b = try Buffer.initText(testing.allocator, "hello world");
    defer b.deinit();
    try b.setSelections(&.{ .at(0), .at(6) }, 1);
    // typing at both cursors, joined into one step
    try b.edit(&.{ .{ .range = .{ .min = 0, .max = 0 }, .text = "1" }, .{ .range = .{ .min = 6, .max = 6 }, .text = "2" } }, null, 1, .typing);
    try b.edit(&.{ .{ .range = .{ .min = 1, .max = 1 }, .text = "a" }, .{ .range = .{ .min = 8, .max = 8 }, .text = "b" } }, null, 1, .typing);
    try expectText(&b, "1ahello 2bworld");
    try testing.expectEqualSlices(Selection, &.{ .at(2), .at(10) }, b.selections.items);
    try testing.expectEqual(@as(usize, 1), b.primary);
    try testing.expect(b.isModified());
    try testing.expect(try b.undo());
    try expectText(&b, "hello world");
    try testing.expectEqualSlices(Selection, &.{ .at(0), .at(6) }, b.selections.items);
    try testing.expect(!b.isModified());
    try testing.expect(!try b.undo());
    try testing.expect(try b.redo());
    try expectText(&b, "1ahello 2bworld");
    try testing.expect(!try b.redo());
    // a step of another kind is a step of its own
    try b.edit(&.{.{ .range = .{ .min = 0, .max = 2 }, .text = "" }}, null, 0, .deleting);
    try expectText(&b, "hello 2bworld");
    b.markSaved();
    try testing.expect(!b.isModified());
    try testing.expect(try b.undo());
    try expectText(&b, "1ahello 2bworld");
    try testing.expect(b.isModified());
    // an edit after an undo drops what was undone
    try b.replace(.{ .min = 0, .max = 0 }, ">");
    try testing.expect(!try b.redo());
    try expectText(&b, ">1ahello 2bworld");
}

test "text: bad ranges change nothing" {
    var b = try Buffer.initText(testing.allocator, "abc");
    defer b.deinit();
    try testing.expectError(error.RangeOutsideText, b.replace(.{ .min = 2, .max = 9 }, "x"));
    try testing.expectError(error.RangesOverlap, b.edit(&.{ .{ .range = .{ .min = 0, .max = 2 }, .text = "" }, .{ .range = .{ .min = 1, .max = 3 }, .text = "" } }, null, 0, .other));
    try expectText(&b, "abc");
    try testing.expect(!b.isModified());
}

test "text: overlapping selections merge" {
    var b = try Buffer.initText(testing.allocator, "0123456789");
    defer b.deinit();
    try b.setSelections(&.{ .{ .cursor = 5, .mark = 2 }, .at(9), .{ .cursor = 4, .mark = 7 }, .at(9) }, 1);
    try testing.expectEqualSlices(Selection, &.{ .{ .cursor = 7, .mark = 2 }, .at(9) }, b.selections.items);
    try testing.expectEqual(@as(usize, 1), b.primary);
}

test "text: selections an edit brings together merge, and come back on undo" {
    var b = try Buffer.initText(testing.allocator, "abcd");
    defer b.deinit();
    try b.setSelections(&.{ .at(1), .at(3) }, 1);
    try b.edit(&.{.{ .range = .{ .min = 1, .max = 3 }, .text = "" }}, null, 0, .other);
    try testing.expectEqualSlices(Selection, &.{.at(1)}, b.selections.items);
    try testing.expect(try b.undo());
    try testing.expectEqualSlices(Selection, &.{ .at(1), .at(3) }, b.selections.items);
    try testing.expect(try b.redo());
    try testing.expectEqualSlices(Selection, &.{.at(1)}, b.selections.items);
}

test "text: changes for a parser" {
    var b = try Buffer.initText(testing.allocator, "ab\ncd\nef");
    defer b.deinit();
    b.track_changes = true;
    try b.replace(.{ .min = 1, .max = 4 }, "X\nY\nZ");
    try expectText(&b, "aX\nY\nZd\nef");
    try testing.expectEqual(@as(usize, 1), b.changes.items.len);
    const c = b.changes.items[0];
    try testing.expectEqual(@as(u64, 1), c.start);
    try testing.expectEqual(@as(u64, 4), c.old_end);
    try testing.expectEqual(@as(u64, 6), c.new_end);
    try testing.expectEqual(text.Point{ .row = 0, .column = 1 }, c.start_point);
    try testing.expectEqual(text.Point{ .row = 1, .column = 1 }, c.old_end_point);
    try testing.expectEqual(text.Point{ .row = 2, .column = 1 }, c.new_end_point);
    _ = try b.undo();
    try testing.expectEqual(@as(usize, 2), b.changes.items.len);
    try testing.expectEqual(@as(u64, 6), b.changes.items[1].old_end);
    try testing.expectEqual(@as(u64, 4), b.changes.items[1].new_end);
}

test "text: characters" {
    var b = try Buffer.initText(testing.allocator, "a\xc3\xa9\xe2\x82\xacb");
    defer b.deinit();
    try testing.expectEqual(@as(u64, 1), b.nextChar(0));
    try testing.expectEqual(@as(u64, 3), b.nextChar(1));
    try testing.expectEqual(@as(u64, 6), b.nextChar(3));
    try testing.expectEqual(@as(u64, 3), b.prevChar(6));
    try testing.expectEqual(@as(u64, 1), b.prevChar(3));
    try testing.expectEqual(@as(u64, 7), b.nextChar(7));
}

/// Checks `b` against `model`, its text in one piece.
fn expectModel(b: *const Buffer, model: []const u8, random: std.Random) !void {
    try testing.expectEqual(@as(u64, model.len), b.len());
    try expectText(b, model);
    var lines: u64 = 1;
    for (model, 0..) |c, i| if (c == '\n') {
        try testing.expectEqual(@as(u64, i + 1), b.lineStart(lines));
        lines += 1;
    };
    try testing.expectEqual(lines, b.lineCount());
    for (0..20) |_| {
        const at = random.uintAtMost(u64, model.len);
        try testing.expectEqual(@as(u64, std.mem.countScalar(u8, model[0..@intCast(at)], '\n')), b.lineOf(at));
    }
}

test "text: random edits follow a model, undone and made again" {
    const gpa = testing.allocator;
    var prng: std.Random.Xoshiro256 = .init(1);
    const random = prng.random();
    var model: std.ArrayList(u8) = .empty;
    defer model.deinit(gpa);
    for (0..2000) |_| try model.append(gpa, if (random.uintLessThan(u8, 10) == 0) '\n' else 'a' + random.uintLessThan(u8, 26));
    var b = try Buffer.initText(gpa, model.items);
    defer b.deinit();
    const first = try gpa.dupe(u8, model.items);
    defer gpa.free(first);
    var ins: [12]u8 = undefined;
    for (0..1500) |step| {
        const a = random.uintAtMost(usize, model.items.len);
        const z = @min(model.items.len, a + random.uintLessThan(usize, 8));
        const n = random.uintLessThan(usize, ins.len);
        for (ins[0..n]) |*c| c.* = if (random.boolean()) '\n' else 'A' + random.uintLessThan(u8, 26);
        try b.replace(.{ .min = a, .max = z }, ins[0..n]);
        try model.replaceRange(gpa, a, z - a, ins[0..n]);
        if (step % 100 == 0) try expectModel(&b, model.items, random);
    }
    try expectModel(&b, model.items, random);
    const last = try gpa.dupe(u8, model.items);
    defer gpa.free(last);
    while (try b.undo()) {}
    try expectModel(&b, first, random);
    while (try b.redo()) {}
    try expectModel(&b, last, random);
}

test "text: a large file" {
    // 16 MiB in 262144 lines, edited 20000 times, then undone
    const gpa = testing.allocator;
    const line_len = 64;
    const lines = 1 << 18;
    const bytes = try gpa.alloc(u8, line_len * lines);
    for (0..lines) |i| {
        const line = bytes[i * line_len ..][0..line_len];
        @memset(line, 'x');
        line[line_len - 1] = '\n';
    }
    var b = try Buffer.initOwned(gpa, bytes, bytes);
    defer b.deinit();
    try testing.expectEqual(@as(u64, lines + 1), b.lineCount());
    var prng: std.Random.Xoshiro256 = .init(2);
    const random = prng.random();
    for (0..20000) |_| {
        const at = random.uintAtMost(u64, b.len());
        if (random.boolean()) {
            try b.replace(.{ .min = at, .max = at }, "ab\n");
        } else {
            try b.replace(.{ .min = at, .max = @min(b.len(), at + 3) }, "");
        }
        const row = random.uintLessThan(u64, b.lineCount());
        try testing.expect(b.lineOf(b.lineStart(row)) == row);
    }
    while (try b.undo()) {}
    try testing.expectEqual(@as(u64, lines + 1), b.lineCount());
    try testing.expectEqual(@as(u64, line_len * lines), b.len());
    try testing.expectEqual(@as(u64, 64 * 1000), b.lineStart(1000));
}

test "text: typing after a save is a change" {
    var b = try Buffer.initText(testing.allocator, "ab");
    defer b.deinit();
    try b.setSelections(&.{.at(2)}, 0);
    try b.edit(&.{.{ .range = .{ .min = 2, .max = 2 }, .text = "c" }}, null, 0, .typing);
    b.markSaved();
    try b.edit(&.{.{ .range = .{ .min = 3, .max = 3 }, .text = "d" }}, null, 0, .typing);
    try testing.expect(b.isModified());
    try testing.expect(try b.undo());
    try expectText(&b, "abc");
    try testing.expect(!b.isModified());
}

fn madeAndFreed(gpa: std.mem.Allocator) !void {
    var b = try Buffer.initText(gpa, "a\nb\n");
    b.deinit();
}

test "text buffer: memory running out leaves nothing behind" {
    try testing.checkAllAllocationFailures(testing.allocator, madeAndFreed, .{});
}
