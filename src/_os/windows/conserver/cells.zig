//! The console calls that read and write the screen's cells: filled, as
//! rectangles, as text and attributes on their own, and moved. Learned from
//! microsoft/terminal's `src/host/directio.cpp`, `_output.cpp`, `output.cpp`
//! and `getset.cpp`.
const std = @import("std");
const win32 = @import("win32");
const attributes = @import("attributes.zig");
const bodies = @import("bodies.zig");
const cell = @import("../../../vt/cell.zig");
const codepage = @import("codepage.zig");
const host = @import("../../../vt/host.zig");
const messages = @import("messages.zig");
const width = @import("../../../vt/width.zig");
const Console = @import("Console.zig");
const Driver = @import("Driver.zig");
const Painter = @import("Painter.zig");
const Rect = @import("Rect.zig");
const Request = @import("Request.zig");
const Screen = @import("../../../vt/Screen.zig");
const Wanted = @import("object.zig").Wanted;

const Allocator = std.mem.Allocator;
const Cell = cell.Cell;
const CHAR_INFO = win32.system.console.CHAR_INFO;
const COORD = win32.system.console.COORD;
const Status = messages.Status;
const Error = Request.DataError;

const halves = attributes.leading | attributes.trailing;

fn wholeOf(screen: *const Screen) Rect {
    return .{ .right = screen.columns, .bottom = screen.rows };
}

/// A character a program gives, whose controls are glyphs.
fn printable(unit: u16) u21 {
    return switch (unit) {
        0 => ' ',
        1...0x1F, 0x7F => codepage.glyph(@intCast(unit)),
        0x80...0x9F => '?',
        0xD800...0xDFFF => 0xFFFD,
        else => unit,
    };
}

/// The character that `high` and `low` are the halves of.
fn joined(high: u16, low: u16) ?u21 {
    if (!std.unicode.utf16IsHighSurrogate(high)) return null;
    return std.unicode.utf16DecodeSurrogatePair(&.{ high, low }) catch null;
}

fn isWide(char: u21) bool {
    return char >= 0x80 and width.props(char).width == 2;
}

/// The one unit that `CHAR_INFO` has room for.
fn unitOf(c: *const Cell) u16 {
    if (c.char == 0) return ' ';
    return if (c.char > 0xFFFF or c.joined().len != 0) 0xFFFD else @intCast(c.char);
}

fn attributesOf(c: *const Cell) u16 {
    return attributes.fromStyle(c.style) | switch (c.part) {
        .left => attributes.leading,
        .right => attributes.trailing,
        .whole, .pad => 0,
    };
}

/// Elements written one after the other from a cell on, and over the rows'
/// ends.
const Source = union(enum) {
    fill_unit: u16,
    fill_attribute: u16,
    units: []const u16,
    attributes: []const u16,
};

const Written = struct { elements: usize = 0, cells: usize = 0 };

fn write(screen: *Screen, gpa: Allocator, at: COORD, source: Source, count: usize) Allocator.Error!Written {
    var out: Written = .{};
    if (at.X < 0 or at.Y < 0 or at.X >= screen.columns or at.Y >= screen.rows or count == 0) return out;
    const cells = try gpa.alloc(Cell, screen.columns);
    defer gpa.free(cells);
    var painter: Painter = .begin(screen);
    defer painter.end();
    var from: u16 = @intCast(at.X);
    var r: u16 = @intCast(at.Y);
    while (r < screen.rows and out.elements < count) : (r += 1) {
        @memcpy(cells, screen.row(r));
        const line = cells[from..];
        var n: usize = 0;
        while (n < line.len and out.elements < count) {
            switch (source) {
                .fill_attribute, .attributes => {
                    const value = if (source == .attributes) source.attributes[out.elements] else source.fill_attribute;
                    line[n].style = attributes.toStyle(value);
                    n += 1;
                },
                .fill_unit, .units => {
                    const rest = if (source == .units) source.units[out.elements..count] else &.{source.fill_unit};
                    const pair = if (rest.len > 1) joined(rest[0], rest[1]) else null;
                    const char = pair orelse printable(rest[0]);
                    const wide = isWide(char);
                    const fits = !wide or n + 1 < line.len;
                    line[n] = .{ .char = if (fits) char else ' ', .style = line[n].style, .part = if (wide and fits) .left else .whole };
                    n += 1;
                    if (!fits) break;
                    if (wide) {
                        line[n] = .{ .style = line[n].style, .part = .right };
                        n += 1;
                    }
                    if (pair != null) out.elements += 1;
                },
            }
            out.elements += 1;
        }
        // one of two cells whose half is among them is drawn whole again
        const looks = source == .fill_attribute or source == .attributes;
        const first = if (looks and line[0].part == .right and from > 0) from - 1 else from;
        const end = if (looks and n < line.len and line[n].part == .right) n + 1 else n;
        painter.row(first, r, cells[first .. from + end]);
        out.cells += n;
        from = 0;
    }
    return out;
}

pub fn fill(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.Fill);
    const count = body.length;
    body.length = 0;
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const screen = console.bufferOf(request.object()).screen;
    var unit = body.element;
    switch (body.element_type) {
        .ascii => {
            var units: [2]u16 = @splat(0xFFFD);
            _ = codepage.toWide(console.output_page, &.{@truncate(body.element)}, &units);
            unit = units[0];
        },
        .real_unicode, .false_unicode => {},
        .attribute => {
            body.length = @intCast((try write(screen, gpa, body.at, .{ .fill_attribute = body.element }, count)).cells);
            return .success;
        },
        _ => return .invalid_parameter,
    }
    const whole = @as(usize, screen.columns) * screen.rows;
    if (console.clients.shimOf(request.message.descriptor.process) == .powershell and unit == ' ' and count == whole and body.at.X == 0 and body.at.Y == 0) {
        clear(screen);
        body.length = count;
        return .success;
    }
    body.length = @intCast((try write(screen, gpa, body.at, .{ .fill_unit = unit }, count)).elements);
    return .success;
}

/// What `cls` and `Clear-Host` mean by filling all there is: the lines
/// scrolled away go too.
fn clear(screen: *Screen) void {
    host.send(screen, "\x1b[H\x1b[2J\x1b[3J");
}

pub fn writeString(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.CellString);
    body.records = 0;
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const screen = console.bufferOf(request.object()).screen;
    const in = try request.input(gpa, driver);
    const units: []const u16 = @ptrCast(in[0 .. in.len & ~@as(usize, 1)]);
    switch (body.element_type) {
        .attribute => body.records = @intCast((try write(screen, gpa, body.at, .{ .attributes = units }, units.len)).cells),
        .real_unicode, .false_unicode => body.records = @intCast((try write(screen, gpa, body.at, .{ .units = units }, units.len)).elements),
        .ascii => {
            const wide = try gpa.alloc(u16, in.len);
            defer gpa.free(wide);
            const n = codepage.toWide(console.output_page, in, wide);
            const written = try write(screen, gpa, body.at, .{ .units = wide[0..n] }, n);
            body.records = @intCast(codepage.fromWide(console.output_page, wide[0..written.elements], &.{}));
        },
        _ => return .invalid_parameter,
    }
    return .success;
}

pub fn readString(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.CellString);
    body.records = 0;
    const out = try request.output(gpa);
    const status = Wanted.output_read.check(request.object());
    if (status != .success) return status;
    const screen = console.bufferOf(request.object()).screen;
    const units: []u16 = @ptrCast(out[0 .. out.len & ~@as(usize, 1)]);
    switch (body.element_type) {
        .attribute => body.records = @intCast(readCells(screen, body.at, units.len, .attributes, units)),
        .real_unicode, .false_unicode => body.records = @intCast(readCells(screen, body.at, units.len, .units, units)),
        .ascii => {
            const wide = try gpa.alloc(u16, out.len);
            defer gpa.free(wide);
            const n = readCells(screen, body.at, out.len, .units, wide);
            // none are given where they do not all fit
            const need = codepage.fromWide(console.output_page, wide[0..n], &.{});
            if (need <= out.len) body.records = @intCast(codepage.fromWide(console.output_page, wide[0..n], out));
        },
        _ => return .invalid_parameter,
    }
    request.answer.information = out.len;
    return .success;
}

/// `count` cells from `at` on, over the rows' ends, as attributes or as
/// text, in which a wide character is one: how many `out` got.
fn readCells(screen: *const Screen, at: COORD, count: usize, what: enum { units, attributes }, out: []u16) usize {
    if (at.X < 0 or at.Y < 0 or at.X >= screen.columns or at.Y >= screen.rows) return 0;
    const first = @as(usize, @intCast(at.Y)) * screen.columns + @as(usize, @intCast(at.X));
    const n = @min(count, @as(usize, screen.columns) * screen.rows - first);
    var len: usize = 0;
    for (0..n) |i| {
        const place = first + i;
        const c = &screen.row(@intCast(place / screen.columns))[place % screen.columns];
        const parted = (i == 0 and c.part == .right) or (i + 1 == count and c.part == .left);
        out[len] = switch (what) {
            .attributes => attributesOf(c) & ~(if (parted) halves else 0),
            .units => if (parted) ' ' else if (c.part == .right) continue else unitOf(c),
        };
        len += 1;
    }
    return len;
}

pub fn readRect(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.Cells);
    const wanted: Rect = .of(body.region);
    body.region = wanted.emptied().small();
    const out = try request.output(gpa);
    const status = Wanted.output_read.check(request.object());
    if (status != .success) return status;
    const screen = console.bufferOf(request.object()).screen;
    const infos: []CHAR_INFO = @ptrCast(out[0 .. out.len - out.len % @sizeOf(CHAR_INFO)]);
    if (infos.len < wanted.area()) return .invalid_parameter;
    request.answer.information = out.len;
    const got = wanted.within(wholeOf(screen));
    if (got.isEmpty()) return .success;
    for (@intCast(got.top)..@intCast(got.bottom)) |r| {
        const cells = screen.row(@intCast(r))[@intCast(got.left)..@intCast(got.right)];
        for (cells, infos[wanted.offset(got.left, @intCast(r))..][0..cells.len]) |*c, *info| {
            info.* = .{ .Char = .{ .UnicodeChar = unitOf(c) }, .Attributes = attributesOf(c) };
            // the screen has the character in the first half alone
            if (c.part == .right) info.Char.UnicodeChar = 0;
        }
        for (cells, 0..) |*c, i| {
            if (c.part != .right) continue;
            const row = screen.row(@intCast(r));
            const column = @as(usize, @intCast(got.left)) + i;
            infos[wanted.offset(got.left, @intCast(r)) + i].Char.UnicodeChar = if (column == 0) ' ' else unitOf(&row[column - 1]);
        }
        if (body.unicode == 0) narrow(console.output_page, infos[wanted.offset(got.left, @intCast(r))..][0..cells.len]);
    }
    body.region = got.small();
    return .success;
}

/// Characters as bytes of `page`, those of two over both cells.
fn narrow(page: u32, infos: []CHAR_INFO) void {
    var i: usize = 0;
    while (i < infos.len) : (i += 1) {
        const info = &infos[i];
        var bytes: [8]u8 = @splat(0);
        if (info.Attributes & attributes.leading != 0) {
            if (i + 1 == infos.len) {
                info.* = .{ .Char = .{ .UnicodeChar = ' ' }, .Attributes = info.Attributes & ~halves };
                break;
            }
            // a page whose characters may take more has none
            if (codepage.fromWide(page, &.{info.Char.UnicodeChar}, &bytes) > 2) bytes = @splat(0);
            info.Char = .{ .UnicodeChar = bytes[0] };
            i += 1;
            infos[i].Char = .{ .UnicodeChar = bytes[1] };
        } else if (info.Attributes & attributes.trailing == 0) {
            _ = codepage.fromWide(page, &.{info.Char.UnicodeChar}, &bytes);
            info.Char = .{ .UnicodeChar = bytes[0] };
        }
    }
}

/// Bytes of `page` as characters, those of two bytes in two cells.
fn widen(page: u32, infos: []CHAR_INFO) void {
    var i: usize = 0;
    while (i < infos.len) : (i += 1) {
        const info = &infos[i];
        info.Attributes &= ~halves;
        var bytes = [2]u8{ info.Char.AsciiChar, 0 };
        var units: [2]u16 = @splat(0xFFFD);
        if (!codepage.isLead(page, bytes[0])) {
            _ = codepage.toWide(page, bytes[0..1], &units);
            info.Char = .{ .UnicodeChar = units[0] };
        } else if (i + 1 == infos.len) {
            info.Char = .{ .UnicodeChar = ' ' };
        } else {
            i += 1;
            bytes[1] = infos[i].Char.AsciiChar;
            _ = codepage.toWide(page, &bytes, &units);
            info.* = .{ .Char = .{ .UnicodeChar = units[0] }, .Attributes = info.Attributes | attributes.leading };
            infos[i] = .{ .Char = .{ .UnicodeChar = units[0] }, .Attributes = infos[i].Attributes & ~halves | attributes.trailing };
        }
    }
}

pub fn writeRect(console: *Console, request: *Request, gpa: Allocator, driver: *const Driver) Error!Status {
    const body = request.body(bodies.Cells);
    const wanted: Rect = .of(body.region);
    body.region = wanted.emptied().small();
    const in = try request.input(gpa, driver);
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const screen = console.bufferOf(request.object()).screen;
    const infos: []CHAR_INFO = @ptrCast(in[0 .. in.len - in.len % @sizeOf(CHAR_INFO)]);
    if (wanted.right <= wanted.left or infos.len < wanted.area()) return .invalid_parameter;
    const got = wanted.within(wholeOf(screen));
    if (got.isEmpty()) return .success;
    const cells = try gpa.alloc(Cell, @intCast(got.right - got.left));
    defer gpa.free(cells);
    if (body.unicode == 0) for (0..@intCast(wanted.bottom - wanted.top)) |r| {
        const w: usize = @intCast(wanted.right - wanted.left);
        widen(console.output_page, infos[r * w ..][0..w]);
    };
    var painter: Painter = .begin(screen);
    defer painter.end();
    for (@intCast(got.top)..@intCast(got.bottom)) |r| {
        const line = infos[wanted.offset(got.left, @intCast(r))..][0..cells.len];
        for (cells, line) |*c, info| {
            const a = info.Attributes;
            c.* = .{
                .char = printable(info.Char.UnicodeChar),
                .style = attributes.toStyle(a),
                .part = if (a & attributes.leading != 0) .left else if (a & attributes.trailing != 0) .right else .whole,
            };
        }
        // the two halves of one past U+FFFF
        for (cells[0 .. cells.len - 1], cells[1..], line[0 .. cells.len - 1], line[1..]) |*a, *b, high, low| {
            const char = joined(high.Char.UnicodeChar, low.Char.UnicodeChar) orelse continue;
            a.* = .{ .char = char, .style = a.style, .part = .left };
            b.part = .right;
        }
        painter.row(@intCast(got.left), @intCast(r), cells);
    }
    body.region = got.small();
    return .success;
}

pub fn scroll(console: *Console, request: *Request, gpa: Allocator) Error!Status {
    const body = request.body(bodies.Scroll);
    const status = Wanted.output_write.check(request.object());
    if (status != .success) return status;
    const screen = console.bufferOf(request.object()).screen;
    const all = wholeOf(screen);
    const from: Rect = .of(body.from);
    const dx = @as(i32, body.to.X) - from.left;
    const dy = @as(i32, body.to.Y) - from.top;
    if ((dx == 0 and dy == 0) or from.isEmpty()) return .success;
    const clip = if (body.clipped != 0) Rect.of(body.clip).within(all) else all;
    var unit = body.fill.Char.UnicodeChar;
    if (body.unicode == 0) {
        var units: [2]u16 = @splat(0xFFFD);
        _ = codepage.toWide(console.output_page, &.{body.fill.Char.AsciiChar}, &units);
        unit = units[0];
    }
    const now = attributes.fromStyle(host.pen(screen));
    const look = if (unit == 0 and body.fill.Attributes == 0) now else body.fill.Attributes;
    if (console.clients.shimOf(request.message.descriptor.process) == .cmd and body.clipped == 0 and
        from.left <= 0 and from.top <= 0 and from.right >= all.right and from.bottom >= all.bottom and
        dx == -from.left and body.to.Y <= -all.bottom and unit == ' ' and look == now)
    {
        clear(screen);
        return .success;
    }
    // what stays on the screen and in the clip once moved
    const source = from.within(all).within(clip.moved(-dx, -dy));
    const blank = from.within(clip);
    const w: usize = @intCast(@max(0, source.right - source.left));
    const cells = try gpa.alloc(Cell, source.area());
    defer gpa.free(cells);
    if (cells.len != 0) for (@intCast(source.top)..@intCast(source.bottom), 0..) |r, i| {
        @memcpy(cells[i * w ..][0..w], screen.row(@intCast(r))[@intCast(source.left)..@intCast(source.right)]);
    };
    var painter: Painter = .begin(screen);
    defer painter.end();
    if (!blank.isEmpty()) {
        const empty = try gpa.alloc(Cell, @intCast(blank.right - blank.left));
        defer gpa.free(empty);
        @memset(empty, .{ .char = if (isWide(printable(unit))) ' ' else printable(unit), .style = attributes.toStyle(look) });
        for (@intCast(blank.top)..@intCast(blank.bottom)) |r| painter.row(@intCast(blank.left), @intCast(r), empty);
    }
    if (cells.len != 0) for (@intCast(source.top)..@intCast(source.bottom), 0..) |r, i| {
        painter.row(@intCast(source.left + dx), @intCast(@as(i32, @intCast(r)) + dy), cells[i * w ..][0..w]);
    };
    return .success;
}
