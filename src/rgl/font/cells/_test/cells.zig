//! Tests: the characters drawn to fill a cell meet those beside them, at
//! cells of many sizes.

const std = @import("std");
const rstd = @import("rstd");
const cells = rstd.rgl.font.cells;
const lines = @import("../lines.zig");
const Coverage = @import("../../../image.zig").Image(u8);

const testing = std.testing;

/// Widths and heights a terminal's cells have, from tiny to large.
const sizes = [_][2]u32{ .{ 5, 9 }, .{ 7, 16 }, .{ 8, 15 }, .{ 9, 30 }, .{ 10, 21 }, .{ 15, 40 }, .{ 24, 51 }, .{ 33, 64 } };

fn drawn(gpa: std.mem.Allocator, size: [2]u32, codepoint: u21) !Coverage {
    const cell: Coverage = try .init(gpa, size[0], size[1], 0);
    cells.draw(cell, codepoint);
    return cell;
}

test "font cells: every character draws, down to a cell of one pixel" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (0..0x10000) |c| {
        const codepoint: u21 = @intCast(c);
        if (!cells.has(codepoint)) continue;
        for (sizes) |size| {
            const cell = try drawn(arena.allocator(), size, codepoint);
            try testing.expect(std.mem.max(u8, cell.data) >= 64);
        }
        _ = try drawn(arena.allocator(), .{ 1, 1 }, codepoint);
        _ = arena.reset(.retain_capacity);
    }
}

test "font cells: an arm of a line reaches its edge where the straight line does" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (sizes) |size| for (lines.arms, 0x2500..) |arm, c| {
        const rounded: ?[]const u8 = switch (c) {
            0x256D => ".l.l",
            0x256E => "l..l",
            0x256F => "l.l.",
            0x2570 => ".ll.",
            else => null,
        };
        const weights = rounded orelse arm;
        if (weights[0] == ' ') continue;
        const cell = try drawn(a, size, @intCast(c));
        for (weights, 0..) |weight, side| {
            const across = side < 2;
            const straight = try drawn(a, size, switch (weight) {
                'l' => if (across) 0x2500 else 0x2502,
                'h' => if (across) 0x2501 else 0x2503,
                'd' => if (across) 0x2550 else 0x2551,
                else => 0x20,
            });
            const edge: [2]u32 = .{ if (side == 1) size[0] - 1 else 0, if (side == 3) size[1] - 1 else 0 };
            if (across) {
                for (0..size[1]) |y| try testing.expectEqual(straight.getPixel(edge[0], @intCast(y)), cell.getPixel(edge[0], @intCast(y)));
            } else {
                try testing.expectEqualSlices(u8, straight.row(edge[1]), cell.row(edge[1]));
            }
        }
        _ = arena.reset(.retain_capacity);
    };
}

test "font cells: blocks that make up a cell share no pixel and leave none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pairs = [_][2]u21{ .{ 0x2580, 0x2584 }, .{ 0x258C, 0x2590 }, .{ 0x259A, 0x259E }, .{ 0x2596, 0x259C }, .{ 0x2597, 0x259B }, .{ 0x2598, 0x259F }, .{ 0x259D, 0x2599 } };
    for (sizes) |size| {
        for (pairs) |pair| {
            const one = try drawn(a, size, pair[0]);
            const two = try drawn(a, size, pair[1]);
            for (one.data, two.data) |x, y| try testing.expectEqual(@as(u8, 255), x ^ y);
        }
        const full = try drawn(a, size, 0x2588);
        for (full.data) |x| try testing.expectEqual(@as(u8, 255), x);
        _ = arena.reset(.retain_capacity);
    }
}

test "font cells: a separator covers the whole side it ends" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (sizes) |size| {
        const right = try drawn(a, size, 0xE0B0);
        const left = try drawn(a, size, 0xE0B2);
        var y: u32 = 0;
        while (y < size[1]) : (y += 1) {
            try testing.expect(right.getPixel(0, y) > 0);
            for (0..size[0]) |x| try testing.expectEqual(right.getPixel(@intCast(x), y), left.getPixel(size[0] - 1 - @as(u32, @intCast(x)), y));
        }
        // the tip
        try testing.expect(right.getPixel(size[0] - 1, size[1] / 2) > 0);
        _ = arena.reset(.retain_capacity);
    }
}

/// Checks `codepoint`'s pixels in a cell of 9 by 9: `#` full, `.` none.
fn expectCell(codepoint: u21, comptime want: *const [9 * 9 + 8]u8) !void {
    var cell = try drawn(testing.allocator, .{ 9, 9 }, codepoint);
    defer cell.deinit(testing.allocator);
    var got: [want.len]u8 = undefined;
    for (&got, 0..) |*g, i| g.* = if (i % 10 == 9) '\n' else if (cell.data[i - i / 10] == 0) '.' else '#';
    try testing.expectEqualStrings(want, &got);
}

test "font cells: how light, heavy and double lines join" {
    // light down, heavy right
    try expectCell(0x250D,
        \\.........
        \\.........
        \\.........
        \\....#####
        \\....#####
        \\....#....
        \\....#....
        \\....#....
        \\....#....
    );
    try expectCell(0x2554,
        \\.........
        \\.........
        \\.........
        \\...######
        \\...#.....
        \\...#.####
        \\...#.#...
        \\...#.#...
        \\...#.#...
    );
    try expectCell(0x256C,
        \\...#.#...
        \\...#.#...
        \\...#.#...
        \\####.####
        \\.........
        \\####.####
        \\...#.#...
        \\...#.#...
        \\...#.#...
    );
    // light down from a double line, from its corner and across it
    try expectCell(0x2564,
        \\.........
        \\.........
        \\.........
        \\#########
        \\.........
        \\#########
        \\....#....
        \\....#....
        \\....#....
    );
    try expectCell(0x2552,
        \\.........
        \\.........
        \\.........
        \\....#####
        \\....#....
        \\....#####
        \\....#....
        \\....#....
        \\....#....
    );
    try expectCell(0x256A,
        \\....#....
        \\....#....
        \\....#....
        \\#########
        \\....#....
        \\#########
        \\....#....
        \\....#....
        \\....#....
    );
}
