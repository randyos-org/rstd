//! Puts cells on the screen where the cursor is not, as text and sequences,
//! and leaves the cursor and the look of what the program writes next as
//! they were. A program's saved cursor (DECSC) is not touched.
const std = @import("std");
const cell = @import("../../../vt/cell.zig");
const host = @import("../../../vt/host.zig");
const sgr = @import("../../../vt/sgr.zig");
const width = @import("../../../vt/width.zig");
const Screen = @import("../../../vt/Screen.zig");

const Painter = @This();
const Cell = cell.Cell;

screen: *Screen,
cursor: Screen.Cursor,
pen: cell.Style,
/// What the terminal draws with now; null before anything is drawn.
look: ?cell.Style = null,
inserts: bool,

pub fn begin(screen: *Screen) Painter {
    host.send(screen, "");
    const inserts = screen.modes.insert;
    if (inserts) host.put(screen, "\x1b[4l");
    return .{ .screen = screen, .cursor = host.cursor(screen), .pen = host.pen(screen), .inserts = inserts };
}

pub fn end(self: *Painter) void {
    const at = self.cursor;
    if (at.pending_wrap) {
        // only a character in the last column leaves it so
        self.screen.refresh();
        const cells = self.screen.row(at.row);
        const last: Cell = if (cells[at.column].part == .right) cells[at.column - 1] else cells[at.column];
        self.place(if (last.part == .left) at.column - 1 else at.column, at.row, &last);
    } else host.putCursor(self.screen, at.column, at.row);
    self.use(self.pen);
    if (self.inserts) host.put(self.screen, "\x1b[4h");
    self.screen.refresh();
}

fn use(self: *Painter, style: cell.Style) void {
    if (self.look) |l| if (std.meta.eql(l, style)) return;
    var buf: [sgr.max]u8 = undefined;
    host.put(self.screen, sgr.sequence(&buf, style));
    self.look = style;
}

/// Draws `cells` from `column` on. A half of a wide character with the other
/// one outside them draws both where it says which, else a blank; what they
/// leave of one there before is a blank too. Plain blanks up to the row's end
/// are erased, not written: a narrower screen wraps spaces as it does text,
/// and a screen cleared by filling it would push what it shows out at the top.
pub fn row(self: *Painter, column: u16, r: u16, cells: []const Cell) void {
    if (cells.len == 0) return;
    const after = column + cells.len;
    const next: ?Cell = if (after < self.screen.columns and host.isTail(self.screen, @intCast(after), r)) host.cellAt(self.screen, @intCast(after), r) else null;
    const first = &cells[0];
    var i: usize = 0;
    if (column > 0 and first.part == .right and isWide(first)) {
        self.place(column - 1, r, first);
        i = 1;
    } else if (column > 0 and host.isTail(self.screen, column, r)) {
        self.place(column - 1, r, &.{ .style = host.cellAt(self.screen, column - 1, r).style });
    }
    host.putCursor(self.screen, @intCast(column + i), r);
    const text = if (after == self.screen.columns) @max(i, textEnd(cells)) else cells.len;
    while (i < text) {
        const c = &cells[i];
        const last = i + 1 == cells.len;
        const wide = c.part == .left and (isWide(c) or c.joined().len != 0) and if (last) after < self.screen.columns else cells[i + 1].part == .right;
        const drawn = self.draw(if (c.part == .whole or wide) c else &.{ .style = c.style });
        if (last and wide) return;
        const taken: usize = if (wide) 2 else 1;
        i += taken;
        // the terminal's own width of it may be another
        if (drawn != taken and i < text) host.putCursor(self.screen, @intCast(column + i), r);
    }
    if (text < cells.len) {
        host.putCursor(self.screen, @intCast(column + text), r);
        self.use(.{});
        host.put(self.screen, "\x1b[K");
    }
    if (next) |c| self.place(@intCast(after), r, &.{ .style = c.style });
}

/// Where the plain blanks at the end of `cells` begin.
fn textEnd(cells: []const Cell) usize {
    var n = cells.len;
    while (n > 0) : (n -= 1) {
        const c = &cells[n - 1];
        if (c.part != .whole or c.char > ' ' or c.joined().len != 0 or !std.meta.eql(c.style, .{})) break;
    }
    return n;
}

fn isWide(c: *const Cell) bool {
    return c.char >= 0x80 and width.props(c.char).width == 2;
}

fn place(self: *Painter, column: u16, r: u16, c: *const Cell) void {
    host.putCursor(self.screen, column, r);
    _ = self.draw(c);
}

/// How many cells it takes.
fn draw(self: *Painter, c: *const Cell) usize {
    self.use(c.style);
    var points: [cell.max_marks + 1]u32 = undefined;
    points[0] = if (c.char < ' ') ' ' else c.char;
    const marks = c.joined();
    for (marks, points[1..][0..marks.len]) |m, *p| p.* = m;
    var buf: [points.len * 4]u8 = undefined;
    var n: usize = 0;
    for (points[0 .. marks.len + 1]) |p| {
        n += std.unicode.utf8Encode(@intCast(p), buf[n..]) catch std.unicode.utf8Encode(0xFFFD, buf[n..]) catch unreachable;
    }
    host.put(self.screen, buf[0..n]);
    return width.cluster(points[0 .. marks.len + 1]).width;
}

test {
    if (@import("../../../vt/ghostty.zig").available) _ = @import("_test/painter.zig");
}
