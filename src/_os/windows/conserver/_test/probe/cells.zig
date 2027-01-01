//! Probes of the calls on cells: what each reads, writes, fills and moves,
//! by the screen after it as the console's own functions read it.
const std = @import("std");
const win32 = @import("win32");
const Report = @import("Report.zig");

const console = win32.system.console;
const kernel32 = win32.kernel32;
const L = std.unicode.utf8ToUtf16LeStringLiteral;
const CHAR_INFO = console.CHAR_INFO;

/// Text of several colors, wide characters at the edges and a mark.
const scene = "\x1b[m\x1b[2J\x1b[H0123456789\x1b[31mred\x1b[1;44mbold on blue\x1b[m\r\n" ++
    "\u{4E00}\u{4E8C}\u{4E09} wide e\u{301} \u{1F600} \x1b[7mreverse\x1b[m under\r\n" ++
    "\x1b[38;2;200;30;40mrgb\x1b[38;5;12m120\x1b[m \x1b[92mbright\x1b[m\x1b[3;39H\u{4E00}\x1b[4;1Hrow four\x1b[5;1Hrow five\x1b[6;1Hrow six\x1b[10;5Hlast\x1b[33m";

pub fn run(r: *Report) void {
    _ = kernel32.SetConsoleOutputCP(65001);
    r.mode(7);
    r.write(scene);
    show(r, "scene");
    strings(r);
    rectangles(r);
    fills(r);
    writes(r);
    scrolls(r);
    pages(r);
    // the last characters say that the look and the cursor are as before
    r.write(scene);
    r.write("\x1b[10;40H|");
    r.cursor("wrapping");
    _ = fill(r, .{ 0, 5 }, 'x', 50);
    r.cursor("still");
    r.write("on\r\n");
    r.cursor("after");
}

fn at(x: i16, y: i16) console.COORD {
    return .{ .X = x, .Y = y };
}

/// The screen as characters and attributes.
fn show(r: *Report, name: []const u8) void {
    r.line("{s}", .{name});
    for (0..10) |y| {
        var infos: [40]CHAR_INFO = undefined;
        var region: console.SMALL_RECT = .{ .Left = 0, .Top = @intCast(y), .Right = 39, .Bottom = @intCast(y) };
        if (kernel32.ReadConsoleOutputW(r.out, @ptrCast(&infos), at(40, 1), at(0, 0), &region) == 0) return r.line("  no read", .{});
        row(r, &infos);
    }
    r.cursor("  cursor");
}

fn row(r: *Report, infos: []const CHAR_INFO) void {
    var s: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&s);
    var last: u16 = 7;
    for (infos) |i| {
        if (i.Attributes != last) w.print("<{x}>", .{i.Attributes}) catch break;
        last = i.Attributes;
        const u = i.Char.UnicodeChar;
        if (u >= 0x20 and u < 0x7F) w.writeByte(@intCast(u)) catch break else w.print("[{x}]", .{u}) catch break;
    }
    r.line("  {s}", .{std.mem.trimEnd(u8, w.buffered(), " ")});
}

fn strings(r: *Report) void {
    const places = [_]struct { console.COORD, u32 }{
        .{ at(0, 0), 5 },   .{ at(8, 0), 20 },  .{ at(0, 1), 40 }, .{ at(1, 1), 4 },  .{ at(0, 1), 1 },  .{ at(38, 2), 3 },
        .{ at(35, 2), 10 }, .{ at(0, 9), 100 }, .{ at(40, 0), 1 }, .{ at(-1, 0), 1 }, .{ at(0, 10), 1 },
    };
    for (places) |p| {
        r.line("strings at {d},{d} of {d}", .{ p[0].X, p[0].Y, p[1] });
        var units: [100]u16 = @splat('#');
        var n: u32 = 77;
        r.check("  text", kernel32.ReadConsoleOutputCharacterW(r.out, @ptrCast(&units), p[1], p[0], &n));
        r.text("  text", units[0..@min(n, 100)]);
        n = 77;
        r.check("  attributes", kernel32.ReadConsoleOutputAttribute(r.out, @ptrCast(&units), p[1], p[0], &n));
        r.line("  {d} {any}", .{ n, units[0..@min(n, 100)] });
        var bytes: [100]u8 = undefined;
        n = 77;
        r.check("  bytes", kernel32.ReadConsoleOutputCharacterA(r.out, @ptrCast(&bytes), p[1], p[0], &n));
        r.line("  {d} {x}", .{ n, bytes[0..@min(n, 100)] });
    }
}

fn rectangles(r: *Report) void {
    const regions = [_][4]i16{ .{ 0, 0, 4, 1 }, .{ 1, 1, 6, 2 }, .{ -2, -1, 3, 1 }, .{ 37, 8, 45, 12 }, .{ 5, 5, 4, 4 }, .{ 50, 0, 60, 2 } };
    for (regions) |g| {
        for ([_]bool{ true, false }) |unicode| {
            var infos: [100]CHAR_INFO = undefined;
            for (&infos) |*i| i.* = .{ .Char = .{ .UnicodeChar = '#' }, .Attributes = 1 };
            var region: console.SMALL_RECT = .{ .Left = g[0], .Top = g[1], .Right = g[2], .Bottom = g[3] };
            r.line("rectangle {any}, {}", .{ g, unicode });
            const size = at(10, 6);
            r.check("  read", if (unicode) kernel32.ReadConsoleOutputW(r.out, @ptrCast(&infos), size, at(1, 1), &region) else kernel32.ReadConsoleOutputA(r.out, @ptrCast(&infos), size, at(1, 1), &region));
            r.line("  {d},{d} to {d},{d}", .{ region.Left, region.Top, region.Right, region.Bottom });
            for (0..6) |y| row(r, infos[y * 10 ..][0..10]);
        }
    }
}

fn fill(r: *Report, p: [2]i16, unit: u16, n: u32) u32 {
    var done: u32 = 77;
    r.check("  fill", kernel32.FillConsoleOutputCharacterW(r.out, unit, n, at(p[0], p[1]), &done));
    return done;
}

fn fills(r: *Report) void {
    const units = [_]struct { [2]i16, u16, u32 }{
        .{ .{ 3, 0 }, 'x', 5 },  .{ .{ 35, 3 }, 'y', 10 }, .{ .{ 1, 1 }, 'z', 2 },  .{ .{ 0, 1 }, 0x4E00, 3 }, .{ .{ 36, 4 }, 0x4E00, 3 }, .{ .{ 37, 5 }, 0x4E00, 3 },
        .{ .{ 0, 7 }, 0x1B, 2 }, .{ .{ 2, 7 }, 0, 2 },     .{ .{ 4, 7 }, 0x7F, 1 }, .{ .{ 5, 7 }, 0x85, 1 },   .{ .{ 6, 7 }, 0xD83D, 2 },  .{ .{ 30, 9 }, 'w', 100 },
        .{ .{ 0, 0 }, 'q', 0 },  .{ .{ 40, 0 }, 'q', 1 },  .{ .{ 0, 10 }, 'q', 1 }, .{ .{ -1, 2 }, 'q', 3 },
    };
    for (units) |u| {
        r.line("fill {any} {x} {d}", u);
        r.line("  {d} filled", .{fill(r, u[0], u[1], u[2])});
    }
    show(r, "filled");
    const looks = [_]struct { [2]i16, u16, u32 }{ .{ .{ 2, 0 }, 0x1E, 5 }, .{ .{ 38, 2 }, 0x47, 5 }, .{ .{ 1, 1 }, 0x07, 2 }, .{ .{ 0, 8 }, 0xC09C, 3 }, .{ .{ 5, 8 }, 0x1CF0, 3 }, .{ .{ 38, 9 }, 2, 10 } };
    for (looks) |u| {
        var done: u32 = 77;
        r.line("fill {any} look {x} {d}", u);
        r.check("  fill", kernel32.FillConsoleOutputAttribute(r.out, u[1], u[2], at(u[0][0], u[0][1]), &done));
        r.line("  {d} filled", .{done});
    }
    show(r, "colored");
}

fn writes(r: *Report) void {
    r.write(scene);
    var n: u32 = 77;
    const texts = [_]struct { [2]i16, [:0]const u16 }{
        .{ .{ 5, 0 }, L("text") },        .{ .{ 36, 3 }, L("over the edge") },           .{ .{ 1, 1 }, L("\u{4E8C}x") },
        .{ .{ 38, 5 }, L("a\u{4E00}b") }, .{ .{ 0, 7 }, L("e\u{301}\u{1F600}\t\x01|") }, .{ .{ 37, 9 }, L("cut off") },
    };
    for (texts) |t| {
        n = 77;
        r.line("write {any}", .{t[0]});
        r.check("  write", kernel32.WriteConsoleOutputCharacterW(r.out, @ptrCast(t[1].ptr), @intCast(t[1].len), at(t[0][0], t[0][1]), &n));
        r.line("  {d} written", .{n});
    }
    r.check("bytes", kernel32.WriteConsoleOutputCharacterA(r.out, "\u{E9}\u{4E00}!", 6, at(0, 8), &n));
    r.line("  {d} written", .{n});
    const looks = [_]u16{ 1, 2, 3, 0x4F, 0x8007, 0x100, 0x200, 7 };
    r.check("looks", kernel32.WriteConsoleOutputAttribute(r.out, @ptrCast(&looks), looks.len, at(36, 1), &n));
    r.line("  {d} written", .{n});
    show(r, "written");
    // three rows of four, with a wide one and one parted by the edge
    var infos: [12]CHAR_INFO = undefined;
    for (&infos, 0..) |*i, k| i.* = .{ .Char = .{ .UnicodeChar = @intCast('A' + k) }, .Attributes = @intCast(0x10 + k) };
    infos[1] = .{ .Char = .{ .UnicodeChar = 0x4E00 }, .Attributes = 0x11E };
    infos[2] = .{ .Char = .{ .UnicodeChar = 0x4E00 }, .Attributes = 0x21E };
    infos[7] = .{ .Char = .{ .UnicodeChar = 0x4E00 }, .Attributes = 0x11E };
    infos[8].Char.UnicodeChar = 0x1B;
    for ([_][4]i16{ .{ 10, 4, 13, 6 }, .{ -1, 3, 2, 5 }, .{ 38, 8, 41, 10 }, .{ 0, 6, 1, 6 }, .{ 50, 1, 53, 3 } }) |g| {
        var region: console.SMALL_RECT = .{ .Left = g[0], .Top = g[1], .Right = g[2], .Bottom = g[3] };
        r.line("cells {any}", .{g});
        r.check("  write", kernel32.WriteConsoleOutputW(r.out, @ptrCast(&infos), at(4, 3), at(0, 0), &region));
        r.line("  {d},{d} to {d},{d}", .{ region.Left, region.Top, region.Right, region.Bottom });
    }
    show(r, "cells");
}

fn scrolls(r: *Report) void {
    const S = struct { from: [4]i16, to: [2]i16, clip: ?[4]i16 = null, unit: u16 = '.', look: u16 = 0x1E };
    const all = [_]S{
        .{ .from = .{ 0, 2, 39, 9 }, .to = .{ 0, 1 } },
        .{ .from = .{ 0, 0, 39, 9 }, .to = .{ 0, -2 }, .unit = ' ', .look = 7 },
        .{ .from = .{ 0, 0, 39, 9 }, .to = .{ 0, 3 }, .unit = ' ', .look = 7 },
        .{ .from = .{ 0, 0, 10, 3 }, .to = .{ 5, 2 } },
        .{ .from = .{ 5, 0, 20, 3 }, .to = .{ 0, 0 } },
        .{ .from = .{ 0, 0, 39, 5 }, .to = .{ 2, 1 }, .clip = .{ 3, 1, 12, 4 } },
        .{ .from = .{ -5, -5, 60, 60 }, .to = .{ -7, -4 } },
        .{ .from = .{ 1, 1, 1, 2 }, .to = .{ 20, 5 }, .unit = 0, .look = 0 },
        .{ .from = .{ 0, 0, 5, 5 }, .to = .{ 0, 0 } },
        .{ .from = .{ 5, 5, 4, 4 }, .to = .{ 0, 0 } },
        .{ .from = .{ 0, 0, 39, 9 }, .to = .{ 0, 20 }, .unit = 0x4E00 },
    };
    for (all, 0..) |s, i| {
        r.write(scene);
        const from: console.SMALL_RECT = .{ .Left = s.from[0], .Top = s.from[1], .Right = s.from[2], .Bottom = s.from[3] };
        const clip: ?console.SMALL_RECT = if (s.clip) |c| .{ .Left = c[0], .Top = c[1], .Right = c[2], .Bottom = c[3] } else null;
        const with: CHAR_INFO = .{ .Char = .{ .UnicodeChar = s.unit }, .Attributes = s.look };
        r.line("scroll {d}", .{i});
        r.check("  scroll", kernel32.ScrollConsoleScreenBufferW(r.out, &from, if (clip) |*c| c else null, at(s.to[0], s.to[1]), &with));
        var name: [16]u8 = undefined;
        show(r, std.fmt.bufPrint(&name, "scrolled {d}", .{i}) catch unreachable);
    }
}

/// The calls in bytes, in code pages of one and of two each.
fn pages(r: *Report) void {
    for ([_]u32{ 437, 932 }) |page| {
        r.write(scene);
        _ = kernel32.SetConsoleOutputCP(page);
        r.line("page {d}", .{page});
        var n: u32 = 77;
        r.check("  fill", kernel32.FillConsoleOutputCharacterA(r.out, @bitCast(@as(u8, 0xB1)), 3, at(0, 7), &n));
        r.line("  {d}", .{n});
        r.check("  write", kernel32.WriteConsoleOutputCharacterA(r.out, "a\x82\xA0\xE9b", 5, at(5, 7), &n));
        r.line("  {d}", .{n});
        var infos: [6]CHAR_INFO = undefined;
        for (&infos, "a\x82\xA0\x01b\x82") |*i, b| i.* = .{ .Char = .{ .UnicodeChar = b }, .Attributes = 0x1E };
        var region: console.SMALL_RECT = .{ .Left = 0, .Top = 8, .Right = 5, .Bottom = 8 };
        r.check("  cells", kernel32.WriteConsoleOutputA(r.out, @ptrCast(&infos), at(6, 1), at(0, 0), &region));
        region = .{ .Left = 0, .Top = 1, .Right = 5, .Bottom = 1 };
        r.check("  read", kernel32.ReadConsoleOutputA(r.out, @ptrCast(&infos), at(6, 1), at(0, 0), &region));
        row(r, &infos);
        var bytes: [12]u8 = undefined;
        for ([_]u32{ 3, 4, 12 }) |room| {
            r.check("  bytes", kernel32.ReadConsoleOutputCharacterA(r.out, @ptrCast(&bytes), room, at(0, 1), &n));
            r.line("  {d} {x}", .{ n, bytes[0..@min(n, 12)] });
        }
        show(r, "in the page");
        _ = kernel32.SetConsoleOutputCP(65001);
    }
}
