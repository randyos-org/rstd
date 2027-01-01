//! Our server's answers against those recorded in `recorded/`: each probe's
//! report, `== screen`, and the screen it left. They were recorded on
//! 2026-12-25, on Windows build 26300, when each was last the same as on
//! Microsoft's newer host (`OpenConsole.exe` of
//! Microsoft.Windows.Console.ConPTY 1.25.261221001) but for the differences
//! named at its test. Code page 437 in them is that of an English Windows. A
//! change here is a change of behavior: look at microsoft/terminal
//! (`upstream.txt`) before recording it again.
const std = @import("std");
const Hosted = @import("../Hosted.zig");
const input = @import("../probe/input.zig");
const line = @import("../probe/line.zig");
const recall = @import("../probe/recall.zig");
const window = @import("../probe/window.zig");

const testing = std.testing;
const divider = "== screen\n";

fn expectRecorded(comptime name: []const u8, steps: []const input.Step) !void {
    if (!Hosted.available) return error.SkipZigTest;
    const recorded = @embedFile("recorded/" ++ name ++ ".txt");
    const at = std.mem.find(u8, recorded, divider) orelse return error.TestUnexpectedResult;
    var ours = try Hosted.run(name, .@"64", steps);
    defer ours.deinit();
    try testing.expectEqualStrings(recorded[0..at], ours.report);
    try testing.expectEqualStrings(recorded[at + divider.len ..], ours.screen);
}

// Microsoft's: LNM by a sequence set no mode in that build yet. The screen has
// one underline here, which a sequence and the attribute both mean.
test "conserver recorded: queries" {
    try expectRecorded("queries", &.{});
}

// Microsoft's: without wrapping, the host's own cursor went back to where the
// write began, unlike the terminal it draws in; here text goes on over the
// last column as in a terminal.
test "conserver recorded: text" {
    try expectRecorded("text", &.{});
}

// Microsoft's: step 20, mode 98, was a report of the cursor, whose bytes are
// F3's: the screen answers here and its reports do not come this way, so it is
// the key. In step 23 that host waited for what follows an escape, however
// late; here one that ends what the terminal sent is the key.
test "conserver recorded: input" {
    try expectRecorded("input", &input.steps);
}

// Microsoft's: an event to no group failed with the error got looking for the
// process (34), and a process that an event was sent to after its end stayed
// in the list for good.
test "conserver recorded: ctrl" {
    try expectRecorded("ctrl", &.{});
}

// Microsoft's: in reads too small for it (step 18, mode 87) a character past
// U+FFFF came whole, and then its second half again as another.
test "conserver recorded: line" {
    try expectRecorded("line", &line.steps);
}

// Microsoft's: control characters and halves of a character stayed in the
// cells, whose glyphs are here; the grid lines' attributes stayed too; a
// rectangle in bytes partly outside the screen stayed as characters; the
// halves of a wide character could have two looks; half of one drawn alone at
// an edge was that whole character there; and a wide fill was in every cell.
test "conserver recorded: cells" {
    try expectRecorded("cells", &.{});
}

// Microsoft's: it took the size a program asked for, which its terminal did
// not, and did not tell the terminal of attributes set so.
test "conserver recorded: sizes" {
    try expectRecorded("sizes", &.{});
}

test "conserver recorded: window" {
    try expectRecorded("window", &window.steps);
}

test "conserver recorded: recall" {
    try expectRecorded("recall", &recall.steps);
}

test "conserver recorded: buffers" {
    try expectRecorded("buffers", &.{});
}

test "conserver recorded: low" {
    try expectRecorded("low", &.{});
}

test "conserver recorded: a 32-bit program finds what one of 64 bits does" {
    if (!Hosted.available) return error.SkipZigTest;
    inline for (.{ .{ "queries", &.{} }, .{ "text", &.{} }, .{ "cells", &.{} }, .{ "sizes", &.{} }, .{ "buffers", &.{} }, .{ "low", &.{} }, .{ "window", &window.steps }, .{ "input", &input.steps }, .{ "line", &line.steps }, .{ "recall", &recall.steps } }) |p| {
        var x86 = try Hosted.run(p[0], .@"32", p[1]);
        defer x86.deinit();
        var x64 = try Hosted.run(p[0], .@"64", p[1]);
        defer x64.deinit();
        testing.expectEqualStrings(x64.report, x86.report) catch |err| {
            std.debug.print("{s}\n", .{p[0]});
            return err;
        };
        try testing.expectEqualStrings(x64.screen, x86.screen);
    }
}
