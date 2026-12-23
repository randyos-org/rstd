//! Our server against Microsoft's packaged host: the same probe in a console
//! of each, whose reports and screens must be the same but for the
//! differences listed here, each with its reason.
const std = @import("std");
const Hosted = @import("Hosted.zig");

/// A line of a report, or of the screen, that is not the same.
const Difference = struct { ours: []const u8, packaged: []const u8, why: []const u8 };

const older = "the packaged build is older than the commit read: LNM by a sequence sets no mode there yet";
const underline = "the screen has one underline, which a sequence and the attribute both mean";
const no_wrap = "without wrapping, text goes on over the last column as in a terminal; there the host's own cursor goes back to where the write began, unlike the terminal it draws in";

fn compare(name: []const u8, known: []const Difference) !void {
    if (!Hosted.available) return error.SkipZigTest;
    var ours = try Hosted.run(name, .ours);
    defer ours.deinit();
    var packaged = try Hosted.run(name, .packaged);
    defer packaged.deinit();
    const report = try same(name, "report", ours.report, packaged.report, known);
    const screen = try same(name, "screen", ours.screen, packaged.screen, known);
    if (!report or !screen) return error.TestUnexpectedResult;
}

/// Line by line; says on what line, under what heading, they part.
fn same(name: []const u8, what: []const u8, ours: []const u8, packaged: []const u8, known: []const Difference) !bool {
    var a = std.mem.splitScalar(u8, ours, '\n');
    var b = std.mem.splitScalar(u8, packaged, '\n');
    var heading: []const u8 = "";
    var good = true;
    while (true) {
        const x = a.next();
        const y = b.next();
        if (x == null and y == null) return good;
        const left = x orelse "(no more)";
        const right = y orelse "(no more)";
        if (!std.mem.startsWith(u8, left, " ")) heading = left;
        if (std.mem.eql(u8, left, right)) continue;
        for (known) |k| {
            if (std.mem.eql(u8, k.ours, left) and std.mem.eql(u8, k.packaged, right)) break;
        } else {
            std.debug.print("{s} {s}, {s}:\n  ours     {s}\n  packaged {s}\n", .{ name, what, heading, left, right });
            good = false;
        }
        if (x == null or y == null) return good;
    }
}

test "conserver compare: queries" {
    try compare("queries", &.{
        .{ .ours = "  = f", .packaged = "  = 7", .why = older },
        .{ .ours = "  now 8007", .packaged = "  now 7", .why = underline },
        .{ .ours = "  now c00f", .packaged = "  now 400f", .why = underline },
    });
}

test "conserver compare: text" {
    try compare("text", &.{
        .{ .ours = "  cursor: at 39,0", .packaged = "  cursor: at 0,0", .why = no_wrap },
        .{ .ours = "  after: at 39,0", .packaged = "  after: at 1,0", .why = no_wrap },
        .{ .ours = "  cursor: at 39,0", .packaged = "  cursor: at 6,0", .why = no_wrap },
        .{ .ours = "  after: at 39,0", .packaged = "  after: at 7,0", .why = no_wrap },
    });
}
