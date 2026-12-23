//! Our server against Microsoft's packaged host: the same probe in a console
//! of each, whose reports and screens must be the same but for the
//! differences listed here, each with its reason.
const std = @import("std");
const Hosted = @import("Hosted.zig");
const input = @import("probe/input.zig");
const line = @import("probe/line.zig");
const recall = @import("probe/recall.zig");
const window = @import("probe/window.zig");

/// A line of a report, or of the screen, that is not the same; or all under a
/// heading.
const Difference = struct { ours: []const u8 = "", packaged: []const u8 = "", under: []const u8 = "", why: []const u8 };

const older = "the packaged build is older than the commit read: LNM by a sequence sets no mode there yet";
const underline = "the screen has one underline, which a sequence and the attribute both mean";
const no_wrap = "without wrapping, text goes on over the last column as in a terminal; there the host's own cursor goes back to where the write began, unlike the terminal it draws in";
const f3 = "a report of the cursor and F3 are the same bytes: the screen answers here and its reports do not come this way, so it is the key";
const lone_escape = "that host waits for what follows an escape, however late; here an escape that ends what the terminal sent is the key";
const no_process = "that host answers with the error it got looking for the process, whose number Windows takes for another";
const ended = "that host keeps a process that an event was sent to after its end in the list for good";
const halves = "in reads too small for it, that host gives a character past U+FFFF whole and then its second half again as another";

fn compare(name: []const u8, steps: []const input.Step, known: []const Difference) !void {
    if (!Hosted.available) return error.SkipZigTest;
    var ours = try Hosted.run(name, .@"64", .ours, steps);
    defer ours.deinit();
    var packaged = try Hosted.run(name, .@"64", .packaged, steps);
    defer packaged.deinit();
    const report = try same(name, "report", ours.report, packaged.report, known);
    const screen = try same(name, "screen", ours.screen, packaged.screen, known);
    if (!report or !screen) return error.TestUnexpectedResult;
}

/// Heading by heading (a line with no blank before it, and those under it);
/// says under which they part.
fn same(name: []const u8, what: []const u8, ours: []const u8, packaged: []const u8, known: []const Difference) !bool {
    var a = ours;
    var b = packaged;
    var good = true;
    while (a.len != 0 or b.len != 0) {
        const x = section(&a);
        const y = section(&b);
        if (std.mem.eql(u8, x, y) or isKnown(x, y, known)) continue;
        std.debug.print("{s} {s}, ours:\n{s}{s} {s}, packaged:\n{s}", .{ name, what, x, name, what, y });
        good = false;
    }
    return good;
}

/// Takes the first heading and what is under it off `rest`.
fn section(rest: *[]const u8) []const u8 {
    const all = rest.*;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, all, i, '\n')) |end| {
        i = end + 1;
        if (i == all.len or all[i] != ' ') break;
    } else i = all.len;
    rest.* = all[i..];
    return all[0..i];
}

/// Whether the lines that are not the same are all known.
fn isKnown(ours: []const u8, packaged: []const u8, known: []const Difference) bool {
    for (known) |k| {
        if (k.under.len != 0 and std.mem.startsWith(u8, ours, k.under) and std.mem.startsWith(u8, packaged, k.under)) return true;
    }
    var a = std.mem.splitScalar(u8, ours, '\n');
    var b = std.mem.splitScalar(u8, packaged, '\n');
    while (true) {
        const x = a.next();
        const y = b.next();
        if (x == null and y == null) return true;
        const left = x orelse return false;
        const right = y orelse return false;
        if (std.mem.eql(u8, left, right)) continue;
        for (known) |k| {
            if (std.mem.eql(u8, k.ours, left) and std.mem.eql(u8, k.packaged, right)) break;
        } else return false;
    }
}

test "conserver compare: queries" {
    try compare("queries", &.{}, &.{
        .{ .ours = "  = f", .packaged = "  = 7", .why = older },
        .{ .ours = "  now 8007", .packaged = "  now 7", .why = underline },
        .{ .ours = "  now c00f", .packaged = "  now 400f", .why = underline },
    });
}

test "conserver compare: text" {
    try compare("text", &.{}, &.{
        .{ .ours = "  cursor: at 39,0", .packaged = "  cursor: at 0,0", .why = no_wrap },
        .{ .ours = "  after: at 39,0", .packaged = "  after: at 1,0", .why = no_wrap },
        .{ .ours = "  cursor: at 39,0", .packaged = "  cursor: at 6,0", .why = no_wrap },
        .{ .ours = "  after: at 39,0", .packaged = "  after: at 7,0", .why = no_wrap },
    });
}

test "conserver compare: input" {
    try compare("input", &input.steps, &.{
        .{ .under = "step 20, mode 98\n", .why = f3 },
        .{ .under = "step 23, mode 98\n", .why = lone_escape },
    });
}

test "conserver compare: ctrl" {
    try compare("ctrl", &.{}, &.{
        .{ .ours = "to no group: error 87", .packaged = "to no group: error 34", .why = no_process },
        .{ .under = "alone again: ", .why = ended },
    });
}

test "conserver compare: line" {
    try compare("line", &line.steps, &.{
        .{ .under = "step 18, mode 87\n", .why = halves },
    });
}

const controls = "the screen keeps no control characters or halves of a character: programs that give them mean their glyphs, which these are";
const byte_cells = "that host leaves a rectangle in bytes as characters where part of it was outside the screen";
const one_look = "a character over two cells has one look here";
const own_half = "half of a wide character drawn alone at an edge is that whole character there; here only where the program gives the half, not where moving cells parts it, and never in the next row";
const lines = "the screen has no grid lines, whose attributes mean nothing in a terminal";
const wide_fill = "that host fills with a wide character in every cell, which no screen can show";

test "conserver compare: cells" {
    try compare("cells", &.{}, &.{
        .{ .under = "rectangle { -2, -1, 3, 1 }, false\n", .why = byte_cells },
        .{ .ours = "  [2190][2190]  [2302]?[fffd][fffd]", .packaged = "  [1b][1b][0][0][7f][85][d83d][d83d]", .why = controls },
        .{ .ours = "  <c09c>   <7>  <f0>   <7>", .packaged = "  <c09c>   <7>  <1cf0>   <7>", .why = lines },
        .{ .ours = "  [fffd] <107>[fffd]<207>[fffd]<7>[25cb][263a]|", .packaged = "  e[301][d83d][de00][9][1]|", .why = controls },
        .{ .ours = "  <1e>a<11e>[3042]<21e>[3042]<1e>[263a]b <7>", .packaged = "  <1e>a<11e>[3042]<21e>[3042]<1e>[1]b <7>", .why = controls },
        .{ .under = "cells\n", .why = one_look },
        .{ .under = "scrolled 5\n", .why = own_half },
        .{ .under = "scrolled 7\n", .why = own_half },
        .{ .under = "scrolled 10\n", .why = wide_fill },
    });
}

const asked = "that host takes the size a program asks for, which its terminal does not; here the terminal has the say";
const unsaid = "that host does not tell its terminal of attributes set so";

test "conserver compare: sizes" {
    try compare("sizes", &.{}, &.{
        .{ .under = "got: ok\n", .why = asked },
        .{ .ours = "0: <2e>in its look<7> ", .packaged = "0: in its look", .why = unsaid },
    });
}

test "conserver compare: window" {
    try compare("window", &window.steps, &.{});
}

test "conserver compare: recall" {
    try compare("recall", &recall.steps, &.{});
}

test "conserver compare: buffers" {
    try compare("buffers", &.{}, &.{});
}

test "conserver compare: low" {
    try compare("low", &.{}, &.{});
}

test "conserver compare: a 32-bit program finds what one of 64 bits does" {
    if (!Hosted.available) return error.SkipZigTest;
    inline for (.{ .{ "queries", &.{} }, .{ "text", &.{} }, .{ "cells", &.{} }, .{ "sizes", &.{} }, .{ "buffers", &.{} }, .{ "low", &.{} }, .{ "window", &window.steps }, .{ "input", &input.steps }, .{ "line", &line.steps }, .{ "recall", &recall.steps } }) |p| {
        var x86 = try Hosted.run(p[0], .@"32", .ours, p[1]);
        defer x86.deinit();
        var x64 = try Hosted.run(p[0], .@"64", .ours, p[1]);
        defer x64.deinit();
        std.testing.expectEqualStrings(x64.report, x86.report) catch |err| {
            std.debug.print("{s}\n", .{p[0]});
            return err;
        };
        try std.testing.expectEqualStrings(x64.screen, x86.screen);
    }
}
