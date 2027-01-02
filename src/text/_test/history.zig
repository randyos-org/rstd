//! Tests: the history is a tree; an edit after an undo starts a branch and
//! the old one stays, redo follows the branch last taken, and older and
//! newer go through the states in the order they were made, as Vim's
//! `g-` and `g+`.

const std = @import("std");
const rstd = @import("rstd");
const text = rstd.text;

const testing = std.testing;
const Buffer = text.Buffer;

fn expectText(buf: *const Buffer, want: []const u8) !void {
    const got = try buf.slice(testing.allocator, .{ .min = 0, .max = buf.len() });
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn append(buf: *Buffer, s: []const u8) !void {
    try buf.replace(.{ .min = buf.len(), .max = buf.len() }, s);
}

test "text history: an edit after an undo keeps the old branch" {
    var b = try Buffer.initText(testing.allocator, "");
    defer b.deinit();
    try append(&b, "a"); // 1
    try append(&b, "b"); // 2: "ab"
    try testing.expect(try b.undo());
    try append(&b, "c"); // 3: "ac", a child of 1
    try testing.expectEqual(@as(u64, 3), b.history.currentId());
    try testing.expectEqual(@as(u64, 1), b.history.parentOf(3));
    try testing.expect(!b.history.canRedo());
    // undo and redo follow the new branch
    try testing.expect(try b.undo());
    try expectText(&b, "a");
    try testing.expect(try b.redo());
    try expectText(&b, "ac");
    // older and newer go by the order the states were made
    try testing.expect(try b.older());
    try expectText(&b, "ab");
    try testing.expectEqual(@as(u64, 2), b.history.currentId());
    try testing.expect(try b.older());
    try expectText(&b, "a");
    // redo now follows the branch last taken, to 2
    try testing.expect(try b.redo());
    try expectText(&b, "ab");
    try testing.expect(try b.older());
    try testing.expect(try b.older());
    try expectText(&b, "");
    try testing.expect(!try b.older());
    try testing.expect(!b.history.canUndo());
    for ([_][]const u8{ "a", "ab", "ac" }) |want| {
        try testing.expect(try b.newer());
        try expectText(&b, want);
    }
    try testing.expect(!try b.newer());
    try testing.expect(try b.goTo(2));
    try expectText(&b, "ab");
    try testing.expect(!try b.goTo(2));
    try testing.expect(!try b.goTo(4));
}

test "text history: a state saved is not modified when gone back to on any branch" {
    var b = try Buffer.initText(testing.allocator, "x");
    defer b.deinit();
    try append(&b, "1");
    b.markSaved();
    try testing.expect(try b.undo());
    try append(&b, "2");
    try testing.expect(b.isModified());
    try testing.expect(try b.goTo(1));
    try testing.expect(!b.isModified());
    // typing joins only the newest step, while the text is at it
    try b.setSelections(&.{.at(2)}, 0);
    try b.edit(&.{.{ .range = .{ .min = 2, .max = 2 }, .text = "y" }}, null, 0, .typing);
    try testing.expectEqual(@as(u64, 3), b.history.currentId());
    try b.edit(&.{.{ .range = .{ .min = 3, .max = 3 }, .text = "z" }}, null, 0, .typing);
    try testing.expectEqual(@as(u64, 3), b.history.currentId());
    try expectText(&b, "x1yz");
}

test "text history: random edits and moves through the tree match each state's text" {
    const gpa = testing.allocator;
    var prng: std.Random.Xoshiro256 = .init(3);
    const random = prng.random();
    var b = try Buffer.initText(gpa, "start\n");
    defer b.deinit();
    // the text of each state, by its number
    var states: std.ArrayList([]u8) = .empty;
    defer {
        for (states.items) |s| gpa.free(s);
        states.deinit(gpa);
    }
    try states.append(gpa, try gpa.dupe(u8, "start\n"));
    var ins: [6]u8 = undefined;
    for (0..600) |_| {
        switch (random.uintLessThan(u8, 6)) {
            0, 1 => {
                const a = random.uintAtMost(u64, b.len());
                const z = @min(b.len(), a + random.uintLessThan(u64, 5));
                const n = random.uintLessThan(usize, ins.len);
                for (ins[0..n]) |*c| c.* = if (random.uintLessThan(u8, 4) == 0) '\n' else 'a' + random.uintLessThan(u8, 26);
                try b.replace(.{ .min = a, .max = z }, ins[0..n]);
                try testing.expectEqual(@as(u64, states.items.len), b.history.currentId());
                try states.append(gpa, try b.slice(gpa, .{ .max = b.len() }));
            },
            2 => _ = try b.undo(),
            3 => _ = try b.redo(),
            4 => _ = if (random.boolean()) try b.older() else try b.newer(),
            else => _ = try b.goTo(random.uintLessThan(u64, states.items.len)),
        }
        try expectText(&b, states.items[@intCast(b.history.currentId())]);
    }
}

test "text history: a state descends from the states it was made from" {
    var b = try Buffer.initText(testing.allocator, "");
    defer b.deinit();
    try append(&b, "a"); // 1
    try append(&b, "b"); // 2
    try testing.expect(try b.undo());
    try append(&b, "c"); // 3, a child of 1
    const h = &b.history;
    try testing.expect(h.descends(3, 3));
    try testing.expect(h.descends(3, 1));
    try testing.expect(h.descends(3, 0));
    try testing.expect(!h.descends(3, 2));
    try testing.expect(!h.descends(1, 3));
    try testing.expect(!h.descends(0, 1));
}
